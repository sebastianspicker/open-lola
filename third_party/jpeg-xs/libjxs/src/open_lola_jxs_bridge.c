#include "open_lola_jxs_bridge.h"

#include "libjxs.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool open_lola_jxs_make_rgb_image(xs_image_t* image, int width, int height)
{
    memset(image, 0, sizeof(*image));
    image->ncomps = 3;
    image->width = width;
    image->height = height;
    image->depth = 8;
    for (int component = 0; component < image->ncomps; ++component)
    {
        image->sx[component] = 1;
        image->sy[component] = 1;
    }
    return xs_allocate_image(image, false);
}

static void open_lola_jxs_bgra_to_rgb_image(
    const uint8_t* bgra,
    xs_image_t* image
)
{
    const size_t sample_count = (size_t)image->width * (size_t)image->height;
    for (size_t index = 0; index < sample_count; ++index)
    {
        image->comps_array[0][index] = bgra[index * 4 + 2];
        image->comps_array[1][index] = bgra[index * 4 + 1];
        image->comps_array[2][index] = bgra[index * 4 + 0];
    }
}

static bool open_lola_jxs_rgb_image_to_bgra(
    const xs_image_t* image,
    uint8_t** bgra
)
{
    const size_t sample_count = (size_t)image->width * (size_t)image->height;
    uint8_t* output = (uint8_t*)malloc(sample_count * 4);
    if (!output)
    {
        return false;
    }
    for (size_t index = 0; index < sample_count; ++index)
    {
        output[index * 4 + 0] = (uint8_t)image->comps_array[2][index];
        output[index * 4 + 1] = (uint8_t)image->comps_array[1][index];
        output[index * 4 + 2] = (uint8_t)image->comps_array[0][index];
        output[index * 4 + 3] = 255;
    }
    *bgra = output;
    return true;
}

bool open_lola_jxs_encode_bgra8(
    const uint8_t* bgra,
    int width,
    int height,
    float bits_per_pixel,
    uint8_t** codestream,
    size_t* codestream_size
)
{
    if (!bgra || !codestream || !codestream_size || width <= 0 || height <= 0 || bits_per_pixel <= 0)
    {
        return false;
    }
    *codestream = NULL;
    *codestream_size = 0;

    xs_image_t image;
    if (!open_lola_jxs_make_rgb_image(&image, width, height))
    {
        return false;
    }
    open_lola_jxs_bgra_to_rgb_image(bgra, &image);

    xs_config_t config;
    memset(&config, 0, sizeof(config));
    char config_string[64];
    snprintf(config_string, sizeof(config_string), "rate=%.3f;lh=0;rl=1;gains=visual", bits_per_pixel);
    if (!xs_config_parse_and_init(&config, &image, config_string, sizeof(config_string) - 1))
    {
        xs_free_image(&image);
        return false;
    }
    if (!xs_enc_preprocess_image(&config, &image))
    {
        xs_free_image(&image);
        return false;
    }
    xs_enc_context_t* context = xs_enc_init(&config, &image);
    if (!context)
    {
        xs_free_image(&image);
        return false;
    }

    size_t capacity;
    if (config.bitstream_size_in_bytes == (size_t)-1)
    {
        capacity = (size_t)width * (size_t)height * 3 + 1024 * 1024;
    }
    else
    {
        capacity = (config.bitstream_size_in_bytes + 7) & (~(size_t)0x7);
    }
    uint8_t* output = (uint8_t*)malloc(capacity);
    if (!output)
    {
        xs_enc_close(context);
        xs_free_image(&image);
        return false;
    }

    size_t encoded_size = 0;
    const bool encoded = xs_enc_image(context, &image, output, capacity, &encoded_size);
    xs_enc_close(context);
    xs_free_image(&image);
    if (!encoded || encoded_size == 0)
    {
        free(output);
        return false;
    }
    *codestream = output;
    *codestream_size = encoded_size;
    return true;
}

enum
{
    OPEN_LOLA_JXS_SOC = 0xFF10,
    OPEN_LOLA_JXS_PIH = 0xFF12,
    OPEN_LOLA_JXS_CDT = 0xFF13,
    OPEN_LOLA_JXS_WGT = 0xFF14,
    OPEN_LOLA_JXS_COM = 0xFF15,
    OPEN_LOLA_JXS_SLH = 0xFF20,
    OPEN_LOLA_JXS_CAP = 0xFF50,
    OPEN_LOLA_JXS_PICTURE_HEADER_LENGTH = 26,
    OPEN_LOLA_JXS_COMPONENT_TABLE_LENGTH = 8
};

static unsigned open_lola_jxs_read_u16(const uint8_t* bytes)
{
    return ((unsigned)bytes[0] << 8) | (unsigned)bytes[1];
}

// `segment` starts at the marker and holds all of the `length` bytes that follow it.
static bool open_lola_jxs_picture_header_matches(const uint8_t* segment, unsigned length, int width, int height)
{
    return length == OPEN_LOLA_JXS_PICTURE_HEADER_LENGTH
        && open_lola_jxs_read_u16(segment + 12) == (unsigned)width
        && open_lola_jxs_read_u16(segment + 14) == (unsigned)height
        && open_lola_jxs_read_u16(segment + 16) == 0  // Cw: columns index a fixed upstream array
        && segment[20] == 3;
}

static bool open_lola_jxs_component_table_matches(const uint8_t* segment, unsigned length)
{
    if (length != OPEN_LOLA_JXS_COMPONENT_TABLE_LENGTH)
    {
        return false;
    }
    for (int component = 0; component < 3; ++component)
    {
        if (segment[4 + component * 2] != 8 || segment[5 + component * 2] != 0x11)
        {
            return false;
        }
    }
    return true;
}

// The upstream header parser trusts marker lengths and indexes fixed arrays with them. Walk the header first
// and let only the markers through whose lengths it can consume safely.
static bool open_lola_jxs_header_is_acceptable(const uint8_t* bytes, size_t size, int width, int height)
{
    if (size < 2 || open_lola_jxs_read_u16(bytes) != OPEN_LOLA_JXS_SOC)
    {
        return false;
    }
    bool has_picture_header = false;
    bool has_component_table = false;
    size_t offset = 2;
    while (size - offset >= 4)
    {
        const uint8_t* segment = bytes + offset;
        const unsigned marker = open_lola_jxs_read_u16(segment);
        const unsigned length = open_lola_jxs_read_u16(segment + 2);
        if (marker == OPEN_LOLA_JXS_SLH)
        {
            return has_picture_header && has_component_table;
        }
        if (length < 2 || length > size - offset - 2)
        {
            return false;
        }
        bool acceptable = false;
        switch (marker)
        {
        case OPEN_LOLA_JXS_CAP:
            acceptable = length <= 4;
            break;
        case OPEN_LOLA_JXS_PIH:
            acceptable = !has_picture_header
                && open_lola_jxs_picture_header_matches(segment, length, width, height);
            has_picture_header = true;
            break;
        case OPEN_LOLA_JXS_CDT:
            acceptable = has_picture_header && !has_component_table
                && open_lola_jxs_component_table_matches(segment, length);
            has_component_table = true;
            break;
        case OPEN_LOLA_JXS_WGT:
            acceptable = length % 2 == 0 && length <= 2 + 2 * MAX_NBANDS;
            break;
        case OPEN_LOLA_JXS_COM:
            acceptable = length >= 4;
            break;
        default:
            break;
        }
        if (!acceptable)
        {
            return false;
        }
        offset += 2 + (size_t)length;
    }
    return false;
}

// Decodes a codestream whose header was accepted. `codestream_size` is a multiple of 8.
static bool open_lola_jxs_decode_accepted(
    const uint8_t* codestream,
    size_t codestream_size,
    int expected_width,
    int expected_height,
    uint8_t** bgra,
    int* width,
    int* height
)
{
    xs_config_t config;
    memset(&config, 0, sizeof(config));
    xs_image_t image;
    memset(&image, 0, sizeof(image));
    if (!xs_dec_probe((uint8_t*)codestream, codestream_size, &config, &image))
    {
        return false;
    }
    if (image.ncomps != 3 || image.depth != 8 || image.width != expected_width || image.height != expected_height)
    {
        return false;
    }
    if (!xs_allocate_image(&image, false))
    {
        return false;
    }
    xs_dec_context_t* context = xs_dec_init(&config, &image);
    if (!context)
    {
        xs_free_image(&image);
        return false;
    }
    const bool decoded = xs_dec_bitstream(context, (void*)codestream, codestream_size, &image)
        && xs_dec_postprocess_image(&config, &image);
    xs_dec_close(context);
    if (!decoded)
    {
        xs_free_image(&image);
        return false;
    }
    const bool converted = open_lola_jxs_rgb_image_to_bgra(&image, bgra);
    if (converted)
    {
        *width = image.width;
        *height = image.height;
    }
    xs_free_image(&image);
    return converted;
}

bool open_lola_jxs_decode_bgra8(
    const uint8_t* codestream,
    size_t codestream_size,
    int expected_width,
    int expected_height,
    uint8_t** bgra,
    int* width,
    int* height
)
{
    if (!codestream || codestream_size == 0 || codestream_size > SIZE_MAX - 16 || !bgra || !width || !height)
    {
        return false;
    }
    *bgra = NULL;
    *width = 0;
    *height = 0;
    if (expected_width <= 0 || expected_height <= 0
        || !open_lola_jxs_header_is_acceptable(codestream, codestream_size, expected_width, expected_height))
    {
        return false;
    }

    // Past the end of its buffer the upstream bit reader still reads `size % 8` bytes of every further word.
    // A zero-padded copy whose size is a multiple of 8 makes that nothing, also for a truncated codestream.
    const size_t padded_size = (codestream_size + 15) & ~(size_t)7;
    uint8_t* padded = (uint8_t*)calloc(padded_size, 1);
    if (!padded)
    {
        return false;
    }
    memcpy(padded, codestream, codestream_size);
    const bool decoded = open_lola_jxs_decode_accepted(
        padded, padded_size, expected_width, expected_height, bgra, width, height);
    free(padded);
    return decoded;
}

void open_lola_jxs_free(void* pointer)
{
    free(pointer);
}
