// SPDX-License-Identifier: GPL-2.0-only
/* Same read-only check on the build host and in the upgrade ramfs.
 * Success prints the exact number of UBI PEBs excluding ubinize -E 5.
 * This checks layout and accidental corruption, not publisher authenticity.
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>

enum {
	HEADER = 512, UBI_START = 0x420000, SLOT_SIZE = 0x2200000,
	PEB = 131072, VID = 2048, DATA = 4096, EOF_PEBS = 5
};

static uint8_t block[PEB];
static uint32_t table[256];

static uint32_t be32(const uint8_t *p)
{
	return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 |
	       (uint32_t)p[2] << 8 | p[3];
}

static uint32_t crc(uint32_t value, const uint8_t *p, size_t len)
{
	while (len--)
		value = table[(value ^ *p++) & 255] ^ (value >> 8);
	return value;
}

static int invalid(const char *why)
{
	fprintf(stderr, "vc220-check: %s\n", why);
	return 1;
}

static int valid_header(const uint8_t *p, const char *magic)
{
	return !memcmp(p, magic, 4) && p[4] == 1 &&
	       crc(UINT32_MAX, p, 60) == be32(p + 60);
}

static int volume(const uint8_t *v, const char *name)
{
	return be32(v) && v[12] == 1 && v[14] == 0 && v[15] == strlen(name) &&
	       !memcmp(v + 16, name, strlen(name) + 1) &&
	       crc(UINT32_MAX, v, 168) == be32(v + 168);
}

static int check(FILE *file)
{
	uint8_t h[HEADER];
	uint32_t sum = UINT32_MAX, seq = 0, len, klen, count, i;
	const uint8_t *vid = block + VID, *data = block + DATA;
	long size;

	if (fseek(file, 0, SEEK_END) || (size = ftell(file)) < 0 ||
	    size > SLOT_SIZE || fseek(file, 0, SEEK_SET) ||
	    fread(h, 1, sizeof(h), file) != sizeof(h))
		return invalid("unreadable or oversized file");

	len = be32(h + 0x70);
	klen = be32(h + 0x78);
	if (be32(h) != 0x03000003 || be32(h + 0x34) != 0x4aa13401 ||
	    be32(h + 0x38) != 0x59 || be32(h + 0x3c) != 1 ||
	    be32(h + 0x64) != 0xaa55aa55 || be32(h + 0x68) != 0x80020000 ||
	    be32(h + 0x6c) != 0x80020000)
		return invalid("wrong VC220-G3u v2 hardware or boot header");
	if (len != (uint32_t)size || len < UBI_START + (EOF_PEBS + 3) * PEB ||
	    len % PEB || be32(h + 0x74) != HEADER || klen <= 13 ||
	    klen > UBI_START - HEADER || be32(h + 0x7c) != UBI_START ||
	    be32(h + 0x80) != len - UBI_START)
		return invalid("wrong length or partition boundaries");

	for (i = 0; i < 256; ++i) {
		uint32_t v = i;
		for (int j = 0; j < 8; ++j)
			v = (v >> 1) ^ ((v & 1) ? 0xedb88320u : 0);
		table[i] = v;
	}
	for (i = HEADER; i < UBI_START;) {
		uint32_t n = UBI_START - i < PEB ? UBI_START - i : PEB;
		if (fread(block, 1, n, file) != n)
			return invalid("short kernel");
		if (i == HEADER) {
			/* OpenWrt Build/lzma uses lc=1, lp=2, pb=2 and an 8 MiB
			 * dictionary. The bootloader has a limited staging area. */
			uint32_t output = (uint32_t)block[8] << 24 | (uint32_t)block[7] << 16 |
					  (uint32_t)block[6] << 8 | block[5];
			if (block[0] != 0x6d || be32(block + 1) != 0x00008000 ||
			    !output || output > 7480u * 1024 || be32(block + 9) || block[13])
				return invalid("invalid LZMA header");
		}
		for (uint32_t j = i < HEADER + klen ? HEADER + klen - i : 0; j < n; ++j)
			if (block[j] != 0)
				return invalid("unexpected kernel padding");
		sum = crc(sum, block, n);
		i += n;
	}

	count = (len - UBI_START) / PEB - EOF_PEBS;
	for (i = 0; i < count + EOF_PEBS; ++i) {
		if (fread(block, 1, PEB, file) != PEB)
			return invalid("short UBI block");
		sum = crc(sum, block, PEB);
		if (!i)
			seq = be32(block + 24);
		if (!valid_header(block, "UBI#") || be32(block + 16) != VID ||
		    be32(block + 20) != DATA || be32(block + 24) != seq ||
		    be32(block + 4) != (i < count ? 0x01000000 : 0x01454f46))
			return invalid("invalid UBI erase counter or EOF marker");
		if (i >= count)
			continue;
		if (!valid_header(vid, "UBI!") || vid[5] != 1 ||
		    be32(vid + 8) != (i < 2 ? 0x7fffefff : 0) ||
		    be32(vid + 12) != (i < 2 ? i : i - 2))
			return invalid("invalid UBI volume or block order");
		if (i < 2 && (!volume(data, "rootfs") || be32(data) != count - 2 ||
			      !volume(data + 172, "rootfs_data")))
			return invalid("unexpected UBI volume table");
		if (i == 2 && memcmp(data, "hsqs", 4))
			return invalid("missing SquashFS");
	}
	if (sum != be32(h + 0x98) || fgetc(file) != EOF || ferror(file))
		return invalid("firmware CRC or length mismatch");
	printf("%u\n", (unsigned)count);
	return 0;
}

int main(int argc, char **argv)
{
	FILE *file;
	int result;

	if (argc != 2 || !(file = fopen(argv[1], "rb")))
		return invalid("expected one readable image");
	result = check(file);
	fclose(file);
	return result;
}
