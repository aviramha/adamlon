#pragma once
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Every char * returned here, error messages included, is released with kt_free.
void kt_free(void *_Nullable p);

// MARK: Neural networks (ONNX Runtime)

typedef struct KTSession KTSession;

typedef struct {
    const char *_Nonnull name;
    bool isInt64;                 // otherwise float
    const void *_Nonnull data;
    const int64_t *_Nonnull shape;
    int32_t rank;
} KTTensor;

typedef struct {
    float *_Nullable data;        // released with kt_free
    int64_t count;
    int64_t shape[4];
    int32_t rank;
} KTOutput;

// `inner` names values inside the network that kt_session_run should be able to return besides its outputs.
KTSession *_Nullable kt_session_open(const char *_Nonnull path, int32_t threads, const char *_Nonnull const *_Nonnull inner,
                                     int32_t innerCount, char *_Nullable *_Nonnull error);
void kt_session_close(KTSession *_Nullable session);
char *_Nullable kt_session_metadata(KTSession *_Nonnull session, const char *_Nonnull key);
bool kt_session_run(KTSession *_Nonnull session, const KTTensor *_Nonnull inputs, int32_t inputCount,
                    const char *_Nonnull const *_Nonnull outputNames, KTOutput *_Nonnull outputs, int32_t outputCount,
                    char *_Nullable *_Nonnull error);

// MARK: Reading text in pictures (Tesseract)

typedef struct KTReader KTReader;

typedef struct {
    char *_Nullable text;
    float confidence;             // 0...100
    int32_t x, y, width, height;  // pixels, from the top left
    bool startsParagraph;
    int32_t lineY, lineHeight;    // of the whole line, when this is a word
} KTLine;

KTReader *_Nullable kt_reader_open(const char *_Nonnull dataFolder, const char *_Nonnull languages);
void kt_reader_close(KTReader *_Nullable reader);
// 8-bit grey pixels. `oneBlock` reads the picture as one block, for a selection too small to have a layout.
// `words` returns every word by itself instead of lines.
KTLine *_Nullable kt_reader_lines(KTReader *_Nonnull reader, const uint8_t *_Nonnull grey, int32_t width, int32_t height,
                                  int32_t bytesPerRow, int32_t dpi, bool oneBlock, bool words, int32_t *_Nonnull count);
void kt_lines_free(KTLine *_Nullable lines, int32_t count);

// MARK: Text (Native/, in Rust). These strings are released with ktt_string_free.

typedef struct KTTG2P KTTG2P;
KTTG2P *_Nullable ktt_g2p_new(const char *_Nonnull dataFolder);
char *_Nullable ktt_g2p_english(const KTTG2P *_Nonnull g2p, const char *_Nonnull text);
char *_Nullable ktt_hebrew_words(const char *_Nonnull text);
void ktt_string_free(char *_Nullable s);

#ifdef __cplusplus
}
#endif
