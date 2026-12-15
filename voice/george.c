// George's voice: a small helper, kept apart from Wingsuit itself. It loads the Kokoro model and the
// sherpa-onnx library the user downloaded, then turns each line of text on stdin into a WAV on
// stdout (four bytes of length, then the file; length 0 means it couldn't).
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../vendor/sherpa-onnx/c-api.h"

static char *path(const char *dir, const char *name) { char *p; return asprintf(&p, "%s/%s", dir, name) < 0 ? NULL : p; }

static void reply(const SherpaOnnxGeneratedAudio *a) {
  uint32_t zero = 0;
  if (!a || a->n <= 0) { fwrite(&zero, 4, 1, stdout); fflush(stdout); return; }
  uint32_t bytes = (uint32_t)a->n * 2, total = 44 + bytes, riff = 36 + bytes, sixteen = 16, rate = (uint32_t)a->sample_rate, persec = rate * 2;
  uint16_t one = 1, two = 2, bits = 16;
  fwrite(&total, 4, 1, stdout);
  fwrite("RIFF", 1, 4, stdout); fwrite(&riff, 4, 1, stdout); fwrite("WAVEfmt ", 1, 8, stdout); fwrite(&sixteen, 4, 1, stdout);
  fwrite(&one, 2, 1, stdout); fwrite(&one, 2, 1, stdout); fwrite(&rate, 4, 1, stdout); fwrite(&persec, 4, 1, stdout);
  fwrite(&two, 2, 1, stdout); fwrite(&bits, 2, 1, stdout); fwrite("data", 1, 4, stdout); fwrite(&bytes, 4, 1, stdout);
  for (int32_t i = 0; i < a->n; i++) {
    float f = a->samples[i];
    int16_t s = (int16_t)((f > 1 ? 1 : f < -1 ? -1 : f) * 32767);
    fwrite(&s, 2, 1, stdout);
  }
  fflush(stdout);
}

int main(int argc, char **argv) {
  if (argc < 3) return 2;
  const char *dir = argv[1];
  int32_t speaker = atoi(argv[2]);
  if (!dlopen(path(dir, "libonnxruntime.dylib"), RTLD_NOW | RTLD_GLOBAL)) { fprintf(stderr, "%s\n", dlerror()); return 3; }
  void *lib = dlopen(path(dir, "libsherpa-onnx-c-api.dylib"), RTLD_NOW);
  if (!lib) { fprintf(stderr, "%s\n", dlerror()); return 3; }
  __typeof__(&SherpaOnnxCreateOfflineTts) create = dlsym(lib, "SherpaOnnxCreateOfflineTts");
  __typeof__(&SherpaOnnxOfflineTtsGenerate) generate = dlsym(lib, "SherpaOnnxOfflineTtsGenerate");
  __typeof__(&SherpaOnnxDestroyOfflineTtsGeneratedAudio) drop = dlsym(lib, "SherpaOnnxDestroyOfflineTtsGeneratedAudio");
  if (!create || !generate || !drop) return 4;

  SherpaOnnxOfflineTtsConfig c;
  memset(&c, 0, sizeof c);
  c.model.num_threads = 4;
  c.model.provider = "cpu";
  c.model.kokoro.model = path(dir, "model.int8.onnx");
  c.model.kokoro.voices = path(dir, "voices.bin");
  c.model.kokoro.tokens = path(dir, "tokens.txt");
  c.model.kokoro.data_dir = path(dir, "espeak-ng-data");
  c.model.kokoro.lang = "en-gb-x-rp";
  c.model.kokoro.length_scale = 1.0f;
  c.max_num_sentences = 1;
  const SherpaOnnxOfflineTts *tts = create(&c);
  if (!tts) return 5;

  char *line = NULL;
  size_t size = 0;
  ssize_t n;
  while ((n = getline(&line, &size, stdin)) > 0) {
    if (line[n - 1] == '\n') line[n - 1] = 0;
    const SherpaOnnxGeneratedAudio *a = *line ? generate(tts, line, speaker, 1.0f) : NULL;
    reply(a);
    if (a) drop(a);
  }
  return 0;
}
