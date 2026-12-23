//! Offline frame conversion: debayer, BGR↔RGB, BMP→JPEG.

use super::jpeg::{clamp_jpeg_quality, encode_jpeg};
use image::{DynamicImage, ImageFormat, RgbImage};
use std::fs;
use std::io::{Cursor, Write};
use std::path::{Path, PathBuf};
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ConvertMode {
    Debayer,
    Bgr2Rgb,
    Bmp2Jpeg,
}

impl ConvertMode {
    pub fn parse(s: &str) -> Option<Self> {
        match s.to_ascii_lowercase().as_str() {
            "debayer" => Some(Self::Debayer),
            "bgr2rgb" => Some(Self::Bgr2Rgb),
            "bmp2jpeg" | "bmp2jpg" => Some(Self::Bmp2Jpeg),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BayerPattern {
    Bggr,
    Gbrg,
    Rggb,
    Grbg,
}

impl BayerPattern {
    pub fn parse(s: &str) -> Option<Self> {
        match s.to_ascii_uppercase().as_str() {
            "BGGR" => Some(Self::Bggr),
            "GBRG" => Some(Self::Gbrg),
            "RGGB" => Some(Self::Rggb),
            "GRBG" => Some(Self::Grbg),
            _ => None,
        }
    }

    fn color_at(self, x: u32, y: u32) -> char {
        let phase = match self {
            Self::Bggr => [['B', 'G'], ['G', 'R']],
            Self::Gbrg => [['G', 'B'], ['R', 'G']],
            Self::Rggb => [['R', 'G'], ['G', 'B']],
            Self::Grbg => [['G', 'R'], ['B', 'G']],
        };
        phase[(y & 1) as usize][(x & 1) as usize]
    }
}

#[derive(Debug, Error)]
pub enum ConvertError {
    #[error("invalid dimensions")]
    Dims,
    #[error("Mono8 buffer too short: {0} < {1}")]
    Short(usize, usize),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("image: {0}")]
    Image(String),
    #[error("unknown convert mode")]
    BadMode,
    #[error("unknown Bayer pattern")]
    BadPattern,
    #[error("{0} already exists; pass --overwrite to replace it")]
    Exists(PathBuf),
    #[error("input {0} does not exist")]
    MissingInput(PathBuf),
    #[error("no picture to convert in {0}")]
    NoPicture(PathBuf),
    #[error("{0}: {1}")]
    File(PathBuf, Box<ConvertError>),
}

/// Demosaic packed Mono8 Bayer to packed RGB24 (bilinear-style neighbour sampling).
/// At the borders a missing neighbour is mirrored two pixels inwards, which keeps its filter colour.
pub fn demosaic_mono8(
    pixels: &[u8],
    width: u32,
    height: u32,
    pattern: BayerPattern,
) -> Result<Vec<u8>, ConvertError> {
    if width == 0 || height == 0 {
        return Err(ConvertError::Dims);
    }
    let expected = (width * height) as usize;
    if pixels.len() < expected {
        return Err(ConvertError::Short(pixels.len(), expected));
    }
    let (width, height) = (width as usize, height as usize);
    let row = |y: usize| &pixels[y * width..][..width];
    let mut out = vec![0u8; expected * 3];
    for (y, out_row) in out.chunks_exact_mut(width * 3).enumerate() {
        let (above, below) = neighbours(y, height);
        let first = pattern.color_at(0, y as u32);
        let second = pattern.color_at(1, y as u32);
        demosaic_row(
            [row(above), row(y), row(below)],
            out_row,
            first == 'G',
            first == 'R' || second == 'R',
        );
    }
    Ok(out)
}

/// The indices before and after `index`, mirrored back inside `0..len`.
fn neighbours(index: usize, len: usize) -> (usize, usize) {
    let last = len - 1;
    let before = if index == 0 { last.min(1) } else { index - 1 };
    let after = if index == last {
        last.saturating_sub(1)
    } else {
        index + 1
    };
    (before, after)
}

/// One output row from the mosaic rows above, at and below it. Green sites alternate with
/// red sites on a `red_row` and with blue sites otherwise.
fn demosaic_row(rows: [&[u8]; 3], out: &mut [u8], first_green: bool, red_row: bool) {
    // The interior starts at column 1, so its first site is the opposite of column 0.
    let done = if first_green {
        demosaic_pairs::<false>(rows, out, red_row)
    } else {
        demosaic_pairs::<true>(rows, out, red_row)
    };
    let width = rows[1].len();
    for x in std::iter::once(0).chain(done..width) {
        let (left, right) = neighbours(x, width);
        let [above, row, below] = rows.map(|line| [line[left], line[x], line[right]]);
        let green = (x & 1 == 0) == first_green;
        put_pixel(
            &mut out[x * 3..][..3],
            site(above, row, below, green),
            red_row,
        );
    }
}

/// Fills the interior two columns at a time and returns the first column left over.
fn demosaic_pairs<const GREEN_FIRST: bool>(
    [above, row, below]: [&[u8]; 3],
    out: &mut [u8],
    red_row: bool,
) -> usize {
    let columns = |line: &[u8], from: usize| [line[from], line[from + 1], line[from + 2]];
    let mut done = 1;
    let windows = above
        .windows(4)
        .step_by(2)
        .zip(row.windows(4).step_by(2))
        .zip(below.windows(4).step_by(2));
    for (((above, row), below), pair) in windows.zip(out[3..].as_chunks_mut::<6>().0) {
        let (first, second) = pair.split_at_mut(3);
        let value = site(
            columns(above, 0),
            columns(row, 0),
            columns(below, 0),
            GREEN_FIRST,
        );
        put_pixel(first, value, red_row);
        let value = site(
            columns(above, 1),
            columns(row, 1),
            columns(below, 1),
            !GREEN_FIRST,
        );
        put_pixel(second, value, red_row);
        done += 2;
    }
    done
}

/// The row's own colour, green and the other colour at the centre of a 3x3 neighbourhood.
#[inline(always)]
fn site(above: [u8; 3], row: [u8; 3], below: [u8; 3], green: bool) -> [u8; 3] {
    let horizontal = u16::from(row[0]) + u16::from(row[2]);
    let vertical = u16::from(above[1]) + u16::from(below[1]);
    if green {
        return [(horizontal / 2) as u8, row[1], (vertical / 2) as u8];
    }
    let diagonal =
        u16::from(above[0]) + u16::from(above[2]) + u16::from(below[0]) + u16::from(below[2]);
    let cardinal = (horizontal + vertical) / 4;
    [row[1], cardinal as u8, (diagonal / 4) as u8]
}

/// Writes a site as RGB: the row's own colour is red on a red row and blue otherwise.
#[inline(always)]
fn put_pixel(pixel: &mut [u8], [own, green, other]: [u8; 3], red_row: bool) {
    let (red, blue) = if red_row { (own, other) } else { (other, own) };
    pixel.copy_from_slice(&[red, green, blue]);
}

pub fn bgr_to_rgb(pixels: &[u8]) -> Vec<u8> {
    let mut out = pixels.to_vec();
    swap_red_blue(&mut out);
    out
}

/// Swaps bytes 0 and 2 of every complete 3-byte pixel (BGR <-> RGB).
pub(crate) fn swap_red_blue(pixels: &mut [u8]) {
    for chunk in pixels.as_chunks_mut::<3>().0 {
        chunk.swap(0, 2);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(not(target_os = "linux"), allow(dead_code))] // chosen from V4L2 colour metadata
pub(crate) enum YuvMatrix {
    Bt601,
    Bt709,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[cfg_attr(not(target_os = "linux"), allow(dead_code))] // chosen from V4L2 colour metadata
pub(crate) enum YuvRange {
    Limited,
    Full,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct YuyvColorProfile {
    pub matrix: YuvMatrix,
    pub range: YuvRange,
}

impl Default for YuyvColorProfile {
    fn default() -> Self {
        Self {
            matrix: YuvMatrix::Bt601,
            range: YuvRange::Limited,
        }
    }
}

/// Rounds a value scaled by 256 back to 0..=255.
pub(crate) fn clamp_scaled(value: i32) -> u8 {
    ((value + 128) >> 8).clamp(0, 255) as u8
}

/// The weights the software camera uses for RGB to luma.
pub(crate) fn rgb_luma(red: u8, green: u8, blue: u8) -> u8 {
    ((77u32 * u32::from(red) + 150u32 * u32::from(green) + 29u32 * u32::from(blue)) >> 8) as u8
}

pub(crate) fn yuv_to_rgb(y: i32, u: i32, v: i32, profile: YuyvColorProfile) -> [u8; 3] {
    let d = u - 128;
    let e = v - 128;
    let (y_term, red_v, green_u, green_v, blue_u) = match (profile.range, profile.matrix) {
        (YuvRange::Limited, YuvMatrix::Bt601) => (298 * (y - 16), 409, 100, 208, 516),
        (YuvRange::Limited, YuvMatrix::Bt709) => (298 * (y - 16), 459, 55, 136, 541),
        (YuvRange::Full, YuvMatrix::Bt601) => (256 * y, 359, 88, 183, 454),
        (YuvRange::Full, YuvMatrix::Bt709) => (256 * y, 403, 48, 120, 475),
    };
    [
        clamp_scaled(y_term + red_v * e),
        clamp_scaled(y_term - green_u * d - green_v * e),
        clamp_scaled(y_term + blue_u * d),
    ]
}

/// Convert a single image file according to mode; writes into out_dir.
/// An existing output file is replaced only with `overwrite`.
pub fn convert_image_file(
    path: &Path,
    out_dir: &Path,
    mode: ConvertMode,
    pattern: BayerPattern,
    jpeg_quality: u8,
    overwrite: bool,
) -> Result<PathBuf, ConvertError> {
    fs::create_dir_all(out_dir)?;
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("frame");
    let img = image::open(path).map_err(|e| ConvertError::Image(e.to_string()))?;
    let (name, bytes) = match mode {
        ConvertMode::Bmp2Jpeg => {
            let rgb = img.to_rgb8();
            let jpeg = encode_jpeg(
                rgb.as_raw(),
                rgb.width(),
                rgb.height(),
                "RGB",
                clamp_jpeg_quality(jpeg_quality),
            )
            .map_err(|e| ConvertError::Image(e.to_string()))?;
            (format!("{stem}.jpg"), jpeg)
        }
        ConvertMode::Bgr2Rgb => {
            let rgb = img.to_rgb8();
            let swapped = bgr_to_rgb(rgb.as_raw());
            let png = encode_png(rgb.width(), rgb.height(), swapped)?;
            (format!("{stem}_rgb.png"), png)
        }
        ConvertMode::Debayer => {
            let gray = img.to_luma8();
            let rgb = demosaic_mono8(gray.as_raw(), gray.width(), gray.height(), pattern)?;
            let png = encode_png(gray.width(), gray.height(), rgb)?;
            (format!("{stem}_debayer.png"), png)
        }
    };
    let out = out_dir.join(name);
    write_output(&out, &bytes, overwrite)?;
    Ok(out)
}

fn encode_png(width: u32, height: u32, rgb: Vec<u8>) -> Result<Vec<u8>, ConvertError> {
    let image = RgbImage::from_raw(width, height, rgb).ok_or(ConvertError::Dims)?;
    let mut png = Cursor::new(Vec::new());
    DynamicImage::ImageRgb8(image)
        .write_to(&mut png, ImageFormat::Png)
        .map_err(|e| ConvertError::Image(e.to_string()))?;
    Ok(png.into_inner())
}

fn write_output(path: &Path, bytes: &[u8], overwrite: bool) -> Result<(), ConvertError> {
    if overwrite {
        return Ok(fs::write(path, bytes)?);
    }
    let mut file = fs::File::create_new(path).map_err(|error| match error.kind() {
        std::io::ErrorKind::AlreadyExists => ConvertError::Exists(path.to_path_buf()),
        _ => error.into(),
    })?;
    Ok(file.write_all(bytes)?)
}

/// Whether `path` has a picture extension that `mode` reads.
fn is_input_picture(path: &Path, mode: ConvertMode) -> bool {
    let Some(extension) = path.extension().and_then(|e| e.to_str()) else {
        return false;
    };
    match extension.to_ascii_lowercase().as_str() {
        "bmp" | "png" => true,
        // `bmp2jpeg` writes JPEG files, so it never reads them.
        "jpg" | "jpeg" => mode != ConvertMode::Bmp2Jpeg,
        _ => false,
    }
}

/// Convert all image files in a directory (or a single file).
pub fn convert_path(
    input: impl AsRef<Path>,
    out_dir: impl AsRef<Path>,
    mode: ConvertMode,
    pattern: BayerPattern,
    jpeg_quality: u8,
    overwrite: bool,
) -> Result<Vec<PathBuf>, ConvertError> {
    let input = input.as_ref();
    let out_dir = out_dir.as_ref();
    let mut paths = Vec::new();
    if input.is_dir() {
        for e in fs::read_dir(input)? {
            paths.push(e?.path());
        }
        paths.sort();
    } else if input.is_file() {
        paths.push(input.to_path_buf());
    } else {
        return Err(ConvertError::MissingInput(input.to_path_buf()));
    }
    paths.retain(|path| is_input_picture(path, mode));
    if paths.is_empty() {
        return Err(ConvertError::NoPicture(input.to_path_buf()));
    }
    let mut written = Vec::new();
    for p in paths {
        let converted = convert_image_file(&p, out_dir, mode, pattern, jpeg_quality, overwrite);
        written.push(converted.map_err(|error| match error {
            ConvertError::Exists(_) => error,
            error => ConvertError::File(p.clone(), Box::new(error)),
        })?);
    }
    Ok(written)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn demosaic_bggr_keeps_the_existing_two_by_two_characterization() {
        assert_eq!(
            demosaic_mono8(&[10, 20, 30, 40], 2, 2, BayerPattern::Bggr)
                .expect("valid Bayer buffer"),
            vec![40, 25, 10, 40, 20, 10, 40, 30, 10, 40, 25, 10]
        );
    }
}
