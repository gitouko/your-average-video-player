#pragma once
// Minimal test harness: each test file is one executable run by CTest.
#include <cmath>
#include <cstdio>
#include <functional>
#include <string>
#include <utility>
#include <vector>

namespace check {
inline int failures = 0;
inline std::vector<std::pair<const char *, std::function<void()>>> &registry() {
	static std::vector<std::pair<const char *, std::function<void()>>> tests;
	return tests;
}
struct Register {
	Register(const char *name, std::function<void()> fn) { registry().emplace_back(name, std::move(fn)); }
};
} // namespace check

#define TEST(name) \
	static void name(); \
	static check::Register register_##name(#name, name); \
	static void name()

#define CHECK(cond) \
	do { \
		if (!(cond)) { std::fprintf(stderr, "%s:%d: CHECK(%s) failed\n", __FILE__, __LINE__, #cond); ++check::failures; } \
	} while (0)

#define CHECK_NEAR(a, b, tol) \
	do { \
		double va_ = double(a), vb_ = double(b); \
		if (!(std::abs(va_ - vb_) <= double(tol))) { \
			std::fprintf(stderr, "%s:%d: CHECK_NEAR(%s, %s, %s) failed: %g vs %g\n", __FILE__, __LINE__, #a, #b, #tol, va_, vb_); \
			++check::failures; \
		} \
	} while (0)

int main() {
	for (auto &[name, fn] : check::registry()) {
		int before = check::failures;
		fn();
		std::printf("%s %s\n", check::failures == before ? "ok  " : "FAIL", name);
	}
	return check::failures ? 1 : 0;
}
