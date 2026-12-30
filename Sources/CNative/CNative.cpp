#include "include/CNative.h"
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>
#include <vector>
#include <onnxruntime_cxx_api.h>
#include <leptonica/allheaders.h>
#include <tesseract/baseapi.h>
#include <tesseract/resultiterator.h>

void kt_free(void *p) { free(p); }

struct KTSession {
    Ort::Session session;
};

static Ort::Env &environment() {
    static Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "Adamlon");
    return env;
}

// A protobuf field that holds other fields or a string.
static std::string field(int number, const std::string &content) {
    std::string out(1, (char)(number << 3 | 2));
    size_t length = content.size();
    for (; length > 127; length >>= 7) out += (char)((length & 127) | 128);
    out += (char)length;
    return out + content;
}

KTSession *kt_session_open(const char *path, int32_t threads, const char *const *inner, int32_t innerCount, char **error) {
    try {
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(threads);
        // Without this the worker threads spin, and keep the processor busy between sentences.
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        if (innerCount == 0) return new KTSession{Ort::Session(environment(), path, options)};
        // Two protobuf messages in a row are read as one, with their lists joined. So a second model that has nothing
        // but outputs (graph = 7, output = 12, name = 1) adds them to the first.
        std::ifstream file(path, std::ios::binary);
        std::string model((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
        if (model.empty()) throw std::runtime_error("the file cannot be read");
        std::string outputs;
        for (int32_t i = 0; i < innerCount; i++) outputs += field(12, field(1, inner[i]));
        model += field(7, outputs);
        return new KTSession{Ort::Session(environment(), model.data(), model.size(), options)};
    } catch (const std::exception &e) {
        *error = strdup(e.what());
        return nullptr;
    }
}

void kt_session_close(KTSession *session) { delete session; }

char *kt_session_metadata(KTSession *session, const char *key) {
    try {
        Ort::AllocatorWithDefaultOptions allocator;
        auto value = session->session.GetModelMetadata().LookupCustomMetadataMapAllocated(key, allocator);
        return value ? strdup(value.get()) : nullptr;
    } catch (const std::exception &) {
        return nullptr;
    }
}

bool kt_session_run(KTSession *session, const KTTensor *inputs, int32_t inputCount, const char *const *outputNames,
                    KTOutput *outputs, int32_t outputCount, char **error) {
    for (int32_t i = 0; i < outputCount; i++) outputs[i] = KTOutput{};
    try {
        auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        std::vector<const char *> names;
        std::vector<Ort::Value> values;
        for (int32_t i = 0; i < inputCount; i++) {
            const KTTensor &t = inputs[i];
            size_t count = 1;
            for (int32_t d = 0; d < t.rank; d++) count *= (size_t)t.shape[d];
            names.push_back(t.name);
            if (t.isInt64)
                values.push_back(Ort::Value::CreateTensor<int64_t>(memory, (int64_t *)t.data, count, t.shape, t.rank));
            else
                values.push_back(Ort::Value::CreateTensor<float>(memory, (float *)t.data, count, t.shape, t.rank));
        }
        auto results = session->session.Run(Ort::RunOptions{nullptr}, names.data(), values.data(), values.size(),
                                            outputNames, (size_t)outputCount);
        for (int32_t i = 0; i < outputCount; i++) {
            auto info = results[i].GetTensorTypeAndShapeInfo();
            if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
                throw std::runtime_error(std::string(outputNames[i]) + " is not a float tensor");
            auto shape = info.GetShape();
            if (shape.size() > 4) throw std::runtime_error(std::string(outputNames[i]) + " has too many dimensions");
            size_t count = info.GetElementCount();
            outputs[i].data = (float *)malloc(count * sizeof(float) + 1);
            memcpy(outputs[i].data, results[i].GetTensorData<float>(), count * sizeof(float));
            outputs[i].count = (int64_t)count;
            outputs[i].rank = (int32_t)shape.size();
            for (size_t d = 0; d < shape.size(); d++) outputs[i].shape[d] = shape[d];
        }
        return true;
    } catch (const std::exception &e) {
        for (int32_t i = 0; i < outputCount; i++) {
            free(outputs[i].data);
            outputs[i].data = nullptr;
        }
        *error = strdup(e.what());
        return false;
    }
}

struct KTReader {
    tesseract::TessBaseAPI api;
};

KTReader *kt_reader_open(const char *dataFolder, const char *languages) {
    setMsgSeverity(L_SEVERITY_NONE);   // it reports missing picture formats, which are left out on purpose
    auto reader = std::make_unique<KTReader>();
    if (reader->api.Init(dataFolder, languages, tesseract::OEM_LSTM_ONLY) != 0) return nullptr;
    reader->api.SetVariable("debug_file", "/dev/null");
    return reader.release();
}

void kt_reader_close(KTReader *reader) { delete reader; }

KTLine *kt_reader_lines(KTReader *reader, const uint8_t *grey, int32_t width, int32_t height, int32_t bytesPerRow,
                        int32_t dpi, bool oneBlock, bool words, int32_t *count) {
    const auto level = words ? tesseract::RIL_WORD : tesseract::RIL_TEXTLINE;
    *count = 0;
    std::vector<KTLine> lines;
    auto &api = reader->api;
    api.SetPageSegMode(oneBlock ? tesseract::PSM_SINGLE_BLOCK : tesseract::PSM_AUTO);
    api.SetImage(grey, width, height, 1, bytesPerRow);
    api.SetSourceResolution(dpi);
    if (api.Recognize(nullptr) == 0) {
        std::unique_ptr<tesseract::ResultIterator> it(api.GetIterator());
        if (it) {
            do {
                std::unique_ptr<char[]> text(it->GetUTF8Text(level));
                int l = 0, t = 0, r = 0, b = 0;
                if (!text || !it->BoundingBox(level, &l, &t, &r, &b)) continue;
                int left = l, top = t, right = r, bottom = b;
                it->BoundingBox(tesseract::RIL_TEXTLINE, &left, &top, &right, &bottom);
                lines.push_back({strdup(text.get()), it->Confidence(level), l, t, r - l, b - t,
                                 it->IsAtBeginningOf(tesseract::RIL_PARA), top, bottom - top});
            } while (it->Next(level));
        }
    }
    api.Clear();
    if (lines.empty()) return nullptr;
    auto *out = (KTLine *)malloc(lines.size() * sizeof(KTLine));
    memcpy(out, lines.data(), lines.size() * sizeof(KTLine));
    *count = (int32_t)lines.size();
    return out;
}

void kt_lines_free(KTLine *lines, int32_t count) {
    for (int32_t i = 0; i < count; i++) free(lines[i].text);
    free(lines);
}
