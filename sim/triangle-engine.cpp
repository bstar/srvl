// Component check of cb_triangle_engine against an independent C++ model:
// every destination word after every triangle, the pixel counts, culling,
// clipping, transparency, and that a mesh of triangles sharing edges draws
// each covered pixel exactly once. Memory answers after random stalls.
#include "Vtriangle_engine.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

namespace {
constexpr uint32_t WORDS = 1u << 21;                 // 8 MiB
constexpr uint32_t TEXTURE = 0x200000, SURFACE = 0x100000;
constexpr int WIDTH = 320, HEIGHT = 204;

struct Vertex { int x, y; unsigned u, v; };
struct Triangle { Vertex p[3]; bool transparent; };

std::vector<uint32_t> memory(WORDS), expected(WORDS);
std::mt19937 rng(12345);
Vtriangle_engine *top;
uint64_t ticks;
int stall_percent = 30;

uint16_t pixel(const std::vector<uint32_t> &m, uint32_t byte) {
    uint32_t w = m[byte >> 2];
    return (byte & 2) ? w >> 16 : w & 0xffff;
}
void store(std::vector<uint32_t> &m, uint32_t byte, uint16_t value) {
    uint32_t &w = m[byte >> 2];
    w = (byte & 2) ? (w & 0xffff) | (uint32_t(value) << 16) : (w & 0xffff0000u) | value;
}

// ---- the model ----
struct Result { long sampled = 0, written = 0; };
int64_t edge(const Vertex &a, const Vertex &b, int64_t px, int64_t py) {
    return int64_t(b.x - a.x) * (py - a.y) - int64_t(b.y - a.y) * (px - a.x);
}
bool tie_included(const Vertex &a, const Vertex &b) {
    int dx = b.x - a.x, dy = b.y - a.y;
    return dy > 0 || (dy == 0 && dx < 0);
}
int64_t floor_shift(int64_t v) { return v >= 0 ? v / 16 : -((-v + 15) / 16); }
int32_t gradient(int64_t numerator, int64_t area) {
    __int128 q = (__int128)(numerator < 0 ? -numerator : numerator) * 65536 / area;
    if (q > 0x7fffffff) q = 0x7fffffff;
    return numerator < 0 ? -int32_t(q) : int32_t(q);
}
Result model(const Triangle &t, std::vector<uint32_t> &m, std::vector<int> *coverage = nullptr) {
    Result r;
    const Vertex &a = t.p[0], &b = t.p[1], &c = t.p[2];
    int minx = std::min({a.x, b.x, c.x}), maxx = std::max({a.x, b.x, c.x});
    int miny = std::min({a.y, b.y, c.y}), maxy = std::max({a.y, b.y, c.y});
    int64_t left = floor_shift(minx + 7), right = floor_shift(maxx - 8);
    int64_t topy = floor_shift(miny + 7), bottom = floor_shift(maxy - 8);
    if (left > WIDTH - 1 || right < 0 || topy > HEIGHT - 1 || bottom < 0 || left > right || topy > bottom) return r;
    left = std::max<int64_t>(left, 0); right = std::min<int64_t>(right, WIDTH - 1);
    topy = std::max<int64_t>(topy, 0); bottom = std::min<int64_t>(bottom, HEIGHT - 1);
    int64_t area = int64_t(b.x - a.x) * (c.y - a.y) - int64_t(b.y - a.y) * (c.x - a.x);
    if (area <= 0) return r;
    int64_t du1 = int64_t(b.u) - a.u, du2 = int64_t(c.u) - a.u, dv1 = int64_t(b.v) - a.v, dv2 = int64_t(c.v) - a.v;
    int64_t dx01 = b.x - a.x, dy01 = b.y - a.y, dx02 = c.x - a.x, dy02 = c.y - a.y;
    int32_t gux = gradient(du1 * dy02 - du2 * dy01, area), guy = gradient(du2 * dx01 - du1 * dx02, area);
    int32_t gvx = gradient(dv1 * dy02 - dv2 * dy01, area), gvy = gradient(dv2 * dx01 - dv1 * dx02, area);
    int64_t cx0 = left * 16 + 8, cy0 = topy * 16 + 8;
    uint32_t u0 = uint32_t(a.u) << 16, v0 = uint32_t(a.v) << 16;
    u0 += uint32_t(int64_t(gux) * (cx0 - a.x)) + uint32_t(int64_t(guy) * (cy0 - a.y));
    v0 += uint32_t(int64_t(gvx) * (cx0 - a.x)) + uint32_t(int64_t(gvy) * (cy0 - a.y));
    for (int64_t y = topy; y <= bottom; ++y) {
        for (int64_t x = left; x <= right; ++x) {
            int64_t px = x * 16 + 8, py = y * 16 + 8;
            int64_t e0 = edge(b, c, px, py), e1 = edge(c, a, px, py), e2 = edge(a, b, px, py);
            bool in = (e0 > 0 || (e0 == 0 && tie_included(b, c))) && (e1 > 0 || (e1 == 0 && tie_included(c, a))) &&
                      (e2 > 0 || (e2 == 0 && tie_included(a, b)));
            if (!in) continue;
            uint32_t u = u0 + uint32_t(x - left) * (uint32_t(gux) << 4) + uint32_t(y - topy) * (uint32_t(guy) << 4);
            uint32_t v = v0 + uint32_t(x - left) * (uint32_t(gvx) << 4) + uint32_t(y - topy) * (uint32_t(gvy) << 4);
            uint16_t texel = pixel(m, TEXTURE + ((v >> 24) << 9) + ((u >> 24) << 1));
            ++r.sampled;
            if (t.transparent && !(texel & 0x1000)) continue;
            ++r.written;
            store(m, SURFACE + uint32_t(y) * 640 + uint32_t(x) * 2, texel);
            if (coverage) ++(*coverage)[y * WIDTH + x];
        }
    }
    return r;
}

// ---- the RTL, with a memory that stalls at random ----
struct Pending { bool active = false; int delay = 0; bool write; uint32_t address, data; unsigned mask; } pending;
void tick() {
    top->memory_ready = (rng() % 100) >= unsigned(stall_percent);
    top->memory_response = 0;
    if (pending.active && pending.delay == 0) {
        top->memory_response = 1;
        if (pending.write) {
            uint32_t &w = memory[pending.address >> 2];
            for (int i = 0; i < 4; ++i)
                if (pending.mask & (1u << i)) w = (w & ~(0xffu << (8 * i))) | (pending.data & (0xffu << (8 * i)));
        } else {
            top->memory_read_data = memory[pending.address >> 2];
        }
    }
    top->eval();
    bool accept = top->memory_valid && top->memory_ready;
    if (accept && pending.active && pending.delay) { std::puts("FAIL: second outstanding request"); std::exit(1); }
    top->clk = 1; top->eval(); top->clk = 0; top->eval(); ++ticks;
    if (pending.active && pending.delay == 0) pending.active = false;
    else if (pending.active) --pending.delay;
    if (accept) pending = {true, int(rng() % 5), bool(top->memory_write), top->memory_address, top->memory_data, top->memory_mask};
}

struct Measured { long sampled, written, cycles, reads, writes; };
Measured run(const Triangle &t, uint16_t tag) {
    top->command_tag = tag;
    top->command_transparent = t.transparent;
    top->command_texture = TEXTURE >> 17;
    top->command_destination = SURFACE;
    for (int i = 0; i < 3; ++i) {
        uint64_t word = uint64_t(uint16_t(t.p[i].x)) | uint64_t(uint16_t(t.p[i].y)) << 16 |
                        uint64_t(uint16_t(t.p[i].u)) << 32 | uint64_t(uint16_t(t.p[i].v)) << 48;
        top->command_vertices[2 * i] = uint32_t(word);
        top->command_vertices[2 * i + 1] = uint32_t(word >> 32);
    }
    top->command_valid = 1;
    for (bool accepted = false; !accepted;) {      // the command is taken on the edge after ready
        top->eval();
        accepted = top->command_ready;
        tick();
    }
    top->command_valid = 0;
    top->completion_ready = 0;
    for (long guard = 0; !top->completion_valid; ++guard) {
        tick();
        if (guard > 2000000) { std::puts("FAIL: triangle never completed"); std::exit(1); }
    }
    if (top->completion_tag != tag || top->completion_error || top->protocol_fault) {
        std::printf("FAIL: tag %u error %u fault %u\n", top->completion_tag, top->completion_error, top->protocol_fault);
        std::exit(1);
    }
    Measured m{long(top->sampled_pixels), long(top->written_pixels), long(top->command_cycles),
               long(top->read_requests), long(top->write_requests)};
    top->completion_ready = 1; tick(); top->completion_ready = 0;
    return m;
}

long triangles = 0, drawn_pixels = 0, culled = 0;
void check(const Triangle &t, const char *what) {
    Result want = model(t, expected);
    Measured got = run(t, uint16_t(triangles));
    ++triangles;
    if (got.sampled != want.sampled || got.written != want.written) {
        std::printf("FAIL: %s triangle %ld: sampled %ld/%ld written %ld/%ld\n", what, triangles, got.sampled, want.sampled,
                    got.written, want.written);
        std::exit(1);
    }
    for (uint32_t w = SURFACE / 4; w < (SURFACE + 640 * HEIGHT) / 4; ++w)
        if (memory[w] != expected[w]) {
            uint32_t byte = w * 4 - SURFACE;
            std::printf("FAIL: %s triangle %ld: pixel %u,%u is %08x, model %08x\n", what, triangles, byte % 640 / 2,
                        byte / 640, memory[w], expected[w]);
            std::exit(1);
        }
    drawn_pixels += want.written;
    if (getenv("TRIANGLE_PROGRESS")) std::fprintf(stderr, "%s %ld: %ld pixels, %ld cycles\n", what, triangles, want.written, got.cycles);
    if (!want.sampled) ++culled;
}
int coordinate(int lo, int hi) { return lo + int(rng() % unsigned(hi - lo + 1)); }
Vertex random_vertex(int spread) {
    return {coordinate(-spread, WIDTH * 16 + spread), coordinate(-spread, HEIGHT * 16 + spread), unsigned(rng() & 0xffff),
            unsigned(rng() & 0xffff)};
}
}  // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    top = new Vtriangle_engine;
    top->reset = 1;
    for (int i = 0; i < 4; ++i) tick();
    top->reset = 0;
    for (uint32_t i = 0; i < 65536; ++i) {             // texture: every 7th texel uncovered
        uint16_t value = uint16_t(rng()) & 0x0fff;
        if (i % 7) value |= 0x1000;
        store(memory, TEXTURE + i * 2, value);
    }
    for (uint32_t w = SURFACE / 4; w < (SURFACE + 640 * HEIGHT) / 4; ++w) memory[w] = 0xdead0000u | w;
    expected = memory;

    for (int i = 0; i < 300; ++i) {                     // anywhere, either winding
        Triangle t{{random_vertex(1600), random_vertex(1600), random_vertex(1600)}, (i % 3) == 0};
        check(t, "random");
    }
    for (int i = 0; i < 300; ++i) {                     // small and thin
        Vertex a = random_vertex(0);
        Triangle t{{a, {a.x + coordinate(-90, 90), a.y + coordinate(-90, 90), unsigned(rng() & 0xffff), unsigned(rng() & 0xffff)},
                    {a.x + coordinate(-90, 90), a.y + coordinate(-90, 90), unsigned(rng() & 0xffff), unsigned(rng() & 0xffff)}},
                   (i % 2) == 0};
        check(t, "small");
    }
    const Vertex corners[] = {{-16383, -16384, 0, 0}, {16383, -16384, 65535, 0}, {16383, 16383, 65535, 65535}, {-16384, 16383, 0, 65535}};
    check({{corners[0], corners[1], corners[2]}, false}, "largest");
    check({{corners[0], corners[2], corners[3]}, false}, "largest");
    check({{{0, 0, 0, 0}, {320 * 16, 0, 0, 0}, {640 * 16, 0, 0, 0}}, false}, "collinear");
    check({{{100, 100, 0, 0}, {100, 100, 0, 0}, {100, 100, 0, 0}}, false}, "point");
    check({{{8, 8, 0, 0}, {9, 8, 0, 0}, {8, 9, 0, 0}}, false}, "one pixel centre");
    check({{{-5000, 50, 0, 0}, {-4000, 50, 0, 0}, {-4500, 900, 0, 0}}, false}, "off screen");
    check({{{10, 10, 0, 0}, {5000, 20, 65535, 0}, {30, 3000, 0, 65535}}, false}, "steep gradient");

    // A jittered mesh over more than the screen: every pixel exactly once.
    std::vector<int> coverage(WIDTH * HEIGHT);
    const int columns = 7, rows = 5;
    Vertex grid[rows + 1][columns + 1];
    for (int j = 0; j <= rows; ++j)
        for (int i = 0; i <= columns; ++i) {
            int x = -160 + i * (WIDTH * 16 + 320) / columns, y = -160 + j * (HEIGHT * 16 + 320) / rows;
            if (i && i < columns) x += coordinate(-200, 200);
            if (j && j < rows) y += coordinate(-200, 200);
            if (i == 3 && j == 2) x = grid[j - 1][i].x;          // a vertical edge, an exact tie
            grid[j][i] = {x, y, unsigned(rng() & 0xffff), unsigned(rng() & 0xffff)};
        }
    for (int j = 0; j < rows; ++j)
        for (int i = 0; i < columns; ++i) {
            const Vertex &a = grid[j][i], &b = grid[j][i + 1], &c = grid[j + 1][i + 1], &d = grid[j + 1][i];
            Triangle first{{a, b, c}, false}, second{{a, c, d}, false};
            std::vector<uint32_t> scratch = expected;
            model(first, scratch, &coverage);
            model(second, scratch, &coverage);
            check(first, "mesh");
            check(second, "mesh");
        }
    for (int i = 0; i < WIDTH * HEIGHT; ++i)
        if (coverage[i] != 1) {
            std::printf("FAIL: mesh covers pixel %d,%d %d times\n", i % WIDTH, i / WIDTH, coverage[i]);
            return 1;
        }

    // Throughput of a cube face's worth of pixels without stalls.
    stall_percent = 0;
    Measured big{};
    for (const Triangle &t : {Triangle{{{32 * 16, 0, 0, 0}, {288 * 16, 0, 65535, 0}, {288 * 16, 204 * 16, 65535, 52224}}, false},
                              Triangle{{{32 * 16, 0, 0, 0}, {288 * 16, 204 * 16, 65535, 52224}, {32 * 16, 204 * 16, 0, 52224}}, false}}) {
        Measured m = run(t, 0);
        model(t, expected);
        big.written += m.written; big.cycles += m.cycles; big.reads += m.reads; big.writes += m.writes;
    }
    std::printf("PASS: %ld triangles (%ld culled or off screen), %ld pixels match the model; a 256x204 face takes %ld cycles "
                "(%.2f a pixel, %ld reads, %ld writes) with an unstalled memory answering in 1-5 cycles\n",
                triangles, culled, drawn_pixels, big.cycles, double(big.cycles) / big.written, big.reads, big.writes);
    delete top;
    return 0;
}
