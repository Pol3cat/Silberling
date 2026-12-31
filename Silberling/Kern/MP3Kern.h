#ifndef MP3KERN_H
#define MP3KERN_H
#include <stddef.h>
#include <stdint.h>

/// Schreibt eine MP3-Datei (16 Bit, Stereo, 44,1 kHz). `tag` wird vorangestellt.
/// bitrate in kBit/s, 0 = variabel (V0). Rückgabe 0 = ok, > 0 = errno, < 0 = Fehler von LAME.
int sb_mp3_write(const char *path, const uint8_t *pcm, uint64_t frames,
                 const uint8_t *tag, size_t tagLength, int bitrate);
#endif
