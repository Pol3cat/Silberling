// Prüfsummen und FLAC-Encoder. PCM ist immer 16 Bit, Stereo, 44,1 kHz.
#ifndef AUDIOKERN_H
#define AUDIOKERN_H
#include <stddef.h>
#include <stdint.h>

/// AccurateRip-Prüfsummen (Version 1 und 2) eines Titels.
void sb_accuraterip(const uint8_t *pcm, uint64_t frames, int isFirst, int isLast,
                    uint32_t *v1, uint32_t *v2);

/// Berechnet die v1-Prüfsumme für jeden Versatz von -range bis +range.
/// `pcm` beginnt `range` Samples vor dem Titel und endet `range` Samples danach.
/// `out` braucht 2 * range + 1 Einträge. Nur für mittlere Titel gedacht.
void sb_accuraterip_scan(const uint8_t *pcm, uint64_t trackFrames, uint32_t range, uint32_t *out);

uint32_t sb_crc32(const uint8_t *data, uint64_t length);
void sb_sha1(const uint8_t *data, uint64_t length, uint8_t out[20]);
void sb_md5(const uint8_t *data, uint64_t length, uint8_t out[16]);
/// Spitzenpegel 0…32768
int sb_peak(const uint8_t *pcm, uint64_t frames);

/// Schreibt eine FLAC-Datei. `meta` enthält fertige Metadatenblöcke; der letzte
/// davon muss das "last"-Bit tragen. Rückgabe 0 = ok, sonst errno.
int sb_flac_write(const char *path, const uint8_t *pcm, uint64_t frames,
                  const uint8_t *meta, size_t metaLength);
#endif
