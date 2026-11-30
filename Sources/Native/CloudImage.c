/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "UbuntuNative.h"

#include <TargetConditionals.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#define OFFSET_MASK UINT64_C(0x00fffffffffffe00)
#define COMPRESSED (UINT64_C(1) << 62)
#define MAX_DISK_SIZE (UINT64_C(64) << 30)

static uint32_t read_be32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint64_t read_be64(const uint8_t *p) {
    return (uint64_t)read_be32(p) << 32 | read_be32(p + 4);
}

static bool read_at(int fd, uint64_t size, uint64_t offset, void *data, size_t length) {
    if (offset > size || length > size - offset) return false;
    return pread(fd, data, length, (off_t)offset) == (ssize_t)length;
}

static bool is_zero_block(const uint8_t *data, size_t length) {
    static const uint8_t zeros[65536];
    while (length) {
        size_t count = length < sizeof zeros ? length : sizeof zeros;
        if (memcmp(data, zeros, count)) return false;
        data += count;
        length -= count;
    }
    return true;
}

static bool inflate_cluster(int fd, uint64_t size, unsigned bits, uint64_t entry,
                            uint8_t *compressed, uint8_t *data, size_t cluster) {
    unsigned shift = 70 - bits;
    uint64_t offset = entry & ((UINT64_C(1) << shift) - 1);
    uint64_t sectors = ((entry & (COMPRESSED - 1)) >> shift) + 1;
    uint64_t bytes = sectors * 512 - (offset & 511);
    if (bytes > cluster + 512 || !read_at(fd, size, offset, compressed, (size_t)bytes)) return false;

    z_stream stream = {
        .next_in = compressed, .avail_in = (uInt)bytes,
        .next_out = data, .avail_out = (uInt)cluster
    };
    if (inflateInit2(&stream, -12) != Z_OK) return false;
    int result = inflate(&stream, Z_FINISH);
    bool valid = result == Z_STREAM_END && stream.total_out == cluster;
    inflateEnd(&stream);
    return valid;
}

static int expand(int input, int output, uint64_t input_size, uint64_t minimum_size) {
    uint8_t header[104];
    if (!read_at(input, input_size, 0, header, sizeof header) || read_be32(header) != 0x514649fb) return EINVAL;

    uint32_t version = read_be32(header + 4);
    unsigned bits = read_be32(header + 20);
    uint64_t virtual_size = read_be64(header + 24);
    uint32_t l1_count = read_be32(header + 36);
    uint64_t l1_offset = read_be64(header + 40);
    if ((version != 2 && version != 3) || bits < 9 || bits > 21 ||
        virtual_size == 0 || virtual_size > MAX_DISK_SIZE || minimum_size > MAX_DISK_SIZE ||
        read_be64(header + 8) || read_be32(header + 16) || read_be32(header + 32) ||
        (version == 3 && read_be64(header + 72))) return ENOTSUP;

    size_t cluster = (size_t)1 << bits;
    size_t entries = cluster / sizeof(uint64_t);
    uint64_t l2_span = cluster * (uint64_t)entries;
    uint64_t tables = (virtual_size + l2_span - 1) / l2_span;
    if (tables > l1_count || l1_offset % cluster || l1_offset > input_size ||
        tables * sizeof(uint64_t) > input_size - l1_offset) return EINVAL;

    uint64_t final_size = virtual_size > minimum_size ? virtual_size : minimum_size;
    if (ftruncate(output, (off_t)final_size) < 0) return errno;
    uint8_t *scratch = malloc(cluster * 3 + 512);
    if (!scratch) return ENOMEM;
    uint8_t *l2 = scratch;
    uint8_t *data = scratch + cluster;
    uint8_t *compressed = scratch + cluster * 2;
    int error = 0;
    for (uint64_t table = 0; table < tables && !error; ++table) {
        uint8_t l1[8];
        if (!read_at(input, input_size, l1_offset + table * sizeof l1, l1, sizeof l1)) {
            error = EINVAL;
            break;
        }
        uint64_t l2_offset = read_be64(l1) & OFFSET_MASK;
        if (!l2_offset) continue;
        if (l2_offset % cluster || !read_at(input, input_size, l2_offset, l2, cluster)) {
            error = EINVAL;
            break;
        }
        uint64_t guest = table * l2_span;
        for (size_t i = 0; i < entries && guest < virtual_size; ++i, guest += cluster) {
            uint64_t entry = read_be64(l2 + i * sizeof(uint64_t));
            if (!entry) continue;

            if (entry & COMPRESSED) {
                if (!inflate_cluster(input, input_size, bits, entry, compressed, data, cluster)) {
                    error = EINVAL;
                    break;
                }
            } else {
                uint64_t offset = entry & OFFSET_MASK;
                if ((entry & 1) || !offset) continue;
                if (offset % cluster || !read_at(input, input_size, offset, data, cluster)) {
                    error = EINVAL;
                    break;
                }
            }
            size_t length = virtual_size - guest < cluster ? (size_t)(virtual_size - guest) : cluster;
            if (is_zero_block(data, length)) continue;
            if (pwrite(output, data, length, (off_t)guest) != (ssize_t)length) {
                error = errno ? errno : EIO;
                break;
            }
        }
    }
    free(scratch);
    return error;
}

int ubuntu_expand_image(const char *source, const char *destination, uint64_t minimum_size) {
    int input = open(source, O_RDONLY | O_CLOEXEC);
    if (input < 0) return errno;
    int output = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (output < 0) {
        int error = errno;
        close(input);
        return error;
    }

    struct stat info;
    int error = fstat(input, &info) < 0 ? errno : expand(input, output, (uint64_t)info.st_size, minimum_size);
    if (!error && fsync(output) < 0) error = errno;
    close(output);
    close(input);
    if (error) unlink(destination);
    return error;
}

#if !TARGET_OS_SIMULATOR
#include <lzma.h>
#include <stdio.h>

typedef struct XzInput {
    FILE *file;
    lzma_stream stream;
    uint8_t buffer[65536];
    bool ended;
} XzInput;

static int read_xz(XzInput *input, void *bytes, size_t size, size_t *length) {
    lzma_stream *stream = &input->stream;
    stream->next_out = bytes;
    stream->avail_out = size;
    while (!input->ended && stream->avail_out) {
        if (!stream->avail_in && !feof(input->file)) {
            stream->next_in = input->buffer;
            stream->avail_in = fread(input->buffer, 1, sizeof input->buffer, input->file);
            if (ferror(input->file)) return EIO;
        }
        lzma_ret status = lzma_code(stream, feof(input->file) ? LZMA_FINISH : LZMA_RUN);
        if (status != LZMA_OK && status != LZMA_STREAM_END)
            return status == LZMA_MEM_ERROR || status == LZMA_MEMLIMIT_ERROR ? ENOMEM : EINVAL;
        if (stream->total_out > MAX_DISK_SIZE) return EFBIG;
        input->ended = status == LZMA_STREAM_END;
    }
    *length = size - stream->avail_out;
    return 0;
}

static int read_xz_exact(XzInput *input, void *bytes, size_t length) {
    size_t actual;
    int error = read_xz(input, bytes, length, &actual);
    return error ? error : actual == length ? 0 : EINVAL;
}

static int decode_raw_xz(XzInput *input, FILE *output, uint64_t minimum_size) {
    uint8_t out[65536];
    while (!input->ended) {
        size_t length;
        int error = read_xz(input, out, sizeof out, &length);
        if (error) return error;
        if (is_zero_block(out, length)) {
            if (length && fseeko(output, (off_t)length, SEEK_CUR) != 0) return errno;
        } else if (fwrite(out, 1, length, output) != length) {
            return errno ? errno : EIO;
        }
    }
    uint64_t size = input->stream.total_out > minimum_size ? input->stream.total_out : minimum_size;
    if (fflush(output) != 0 || ftruncate(fileno(output), (off_t)size) != 0) return errno;
    return 0;
}

/* GNU tar stores small numbers in octal and large positive values in base 256. */
static bool tar_number(const uint8_t *field, size_t size, uint64_t *value) {
    uint64_t result = 0;
    if (field[0] == 0x80) {
        for (size_t i = 1; i < size; i++) {
            if (result > (MAX_DISK_SIZE - field[i]) / 256) return false;
            result = result * 256 + field[i];
        }
    } else {
        size_t i = 0;
        while (i < size && field[i] == ' ') i++;
        while (i < size && field[i] >= '0' && field[i] <= '7') {
            result = result * 8 + (uint64_t)(field[i++] - '0');
            if (result > MAX_DISK_SIZE) return false;
        }
        while (i < size) {
            if (field[i] != 0 && field[i] != ' ') return false;
            i++;
        }
    }
    *value = result;
    return true;
}

typedef struct SparseExtent {
    uint64_t offset, length;
} SparseExtent;

/* The Kali cloud archive contains one old-GNU sparse disk.raw. Copy only its
   allocated extents and never interpret an archive entry as an output path. */
static int decode_sparse_tar(XzInput *input, FILE *output, uint64_t unused) {
    (void)unused;
    enum { BLOCK_SIZE = 512, MAX_EXTENTS = 65536 };
    uint8_t block[BLOCK_SIZE], bytes[65536];
    int error = read_xz_exact(input, block, sizeof block);
    if (error) return error;

    uint64_t archived_size, disk_size, checksum;
    unsigned computed = 0;
    for (size_t i = 0; i < sizeof block; i++) computed += i >= 148 && i < 156 ? ' ' : block[i];
    if (memcmp(block, "disk.raw", sizeof "disk.raw") || block[156] != 'S' ||
        memcmp(block + 257, "ustar  ", 7) || !tar_number(block + 148, 8, &checksum) ||
        checksum != computed || !tar_number(block + 124, 12, &archived_size) ||
        !tar_number(block + 483, 12, &disk_size) || !archived_size || disk_size < archived_size) return EINVAL;

    SparseExtent *extents = malloc(MAX_EXTENTS * sizeof *extents);
    if (!extents) return ENOMEM;
    size_t count = 0;
    uint64_t end = 0, total = 0;
    unsigned offset = 386, entries = 4, extensions = 0;
    for (;;) {
        for (unsigned i = 0; i < entries; i++, offset += 24) {
            uint64_t start, length;
            if (!tar_number(block + offset, 12, &start) || !tar_number(block + offset + 12, 12, &length) ||
                start > disk_size || length > disk_size - start) {
                error = EINVAL;
                break;
            }
            if (!length) continue;
            if (start < end || length > archived_size - total || count == MAX_EXTENTS) {
                error = EINVAL;
                break;
            }
            extents[count++] = (SparseExtent){start, length};
            end = start + length;
            total += length;
        }
        if (error || !block[offset]) break;
        if (block[offset] != 1 || ++extensions > (MAX_EXTENTS + 20) / 21) {
            error = EINVAL;
            break;
        }
        error = read_xz_exact(input, block, sizeof block);
        if (error) break;
        offset = 0;
        entries = 21;
    }
    if (!error && total != archived_size) error = EINVAL;
    /* Size the sparse file before writing extents to avoid allocating gaps. */
    if (!error && ftruncate(fileno(output), (off_t)disk_size) != 0) error = errno;
    for (size_t i = 0; i < count && !error; i++) {
        uint64_t position = extents[i].offset;
        uint64_t remaining = extents[i].length;
        while (remaining && !error) {
            size_t length = remaining < sizeof bytes ? (size_t)remaining : sizeof bytes;
            error = read_xz_exact(input, bytes, length);
            if (!error && !is_zero_block(bytes, length) &&
                pwrite(fileno(output), bytes, length, (off_t)position) != (ssize_t)length) error = errno ? errno : EIO;
            position += length;
            remaining -= length;
        }
    }
    free(extents);

    /* Require the tar end markers and consume XZ to its integrity footer. */
    const uint64_t minimum_padding = (BLOCK_SIZE - archived_size % BLOCK_SIZE) % BLOCK_SIZE + 2 * BLOCK_SIZE;
    uint64_t padding = 0;
    while (!error && !input->ended) {
        size_t length;
        error = read_xz(input, bytes, sizeof bytes, &length);
        if (!error && (!is_zero_block(bytes, length) || padding + length > (1u << 20))) error = EINVAL;
        if (!error) padding += length;
    }
    if (!error && padding < minimum_padding) error = EINVAL;
    return error;
}

static int unpack_xz(const char *source, const char *destination, uint64_t minimum_size,
                     int (*decode)(XzInput *, FILE *, uint64_t)) {
    if (minimum_size > MAX_DISK_SIZE) return EFBIG;
    FILE *input = fopen(source, "rb");
    if (!input) return errno;
    FILE *output = fopen(destination, "wbx");
    if (!output) {
        int error = errno;
        fclose(input);
        return error;
    }
    XzInput reader = {.file = input, .stream = LZMA_STREAM_INIT};
    int error = ENOMEM;
    if (lzma_stream_decoder(&reader.stream, UINT64_C(128) << 20, LZMA_CONCATENATED) == LZMA_OK) {
        error = decode(&reader, output, minimum_size);
        lzma_end(&reader.stream);
    }
    if (fclose(output) == EOF && !error) error = errno;
    fclose(input);
    if (error) unlink(destination);
    return error;
}

int ubuntu_unpack_xz(const char *source, const char *destination, uint64_t minimum_size) {
    return unpack_xz(source, destination, minimum_size, decode_raw_xz);
}

int ubuntu_unpack_sparse_tar_xz(const char *source, const char *destination) {
    return unpack_xz(source, destination, 0, decode_sparse_tar);
}
#else
int ubuntu_unpack_xz(const char *source, const char *destination, uint64_t minimum_size) {
    return ENOTSUP;
}
int ubuntu_unpack_sparse_tar_xz(const char *source, const char *destination) {
    return ENOTSUP;
}
#endif
