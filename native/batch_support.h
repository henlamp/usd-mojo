// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/base/work/loops.h>
#include <exception>

namespace {
template <class F> void capture_batch(size_t count, bool parallel, F &&capture) {
    if (!parallel || count < 2) {
        for (size_t i = 0; i < count; ++i)
            capture(i);
        return;
    }
    std::vector<std::exception_ptr> errors(count);
    WorkParallelForN(count, [&](size_t begin, size_t end) {
        for (size_t i = begin; i < end; ++i) {
            try {
                capture(i);
            } catch (...) {
                errors[i] = std::current_exception();
            }
        }
    });
    for (const auto &error : errors)
        if (error)
            std::rethrow_exception(error);
}

template <class T> void batch_buffer(uint64_t *out, const std::vector<T> &buffer) {
    out[0] = reinterpret_cast<uintptr_t>(buffer.data());
    out[1] = buffer.size();
}

template <class... Buffers>
void write_batch_buffers(uint64_t *out, int64_t size, const Buffers &...buffers) {
    require(out && size == int64_t(2 * sizeof...(Buffers)), "Invalid batch metadata extent");
    ((batch_buffer(out, buffers), out += 2), ...);
}
} // namespace
