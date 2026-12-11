#include "check.hpp"
#include "helpers.hpp"

#include <random>
#include <sys/stat.h>

using namespace test;

namespace {
// Brute-force min/max of the source over a frame range.
std::pair<float, float> bruteMinMax(const yavp::Source &s, int channel, int64_t a, int64_t b) {
	float mn = 2, mx = -2;
	for (int64_t f = a; f < b; ++f)
		for (int c = 0; c < s.channels(); ++c) {
			if (channel >= 0 && c != channel) continue;
			float v = s.sample(c, f);
			mn = std::min(mn, v);
			mx = std::max(mx, v);
		}
	return {mn, mx};
}
} // namespace

TEST(samples_round_trip_and_undecoded_is_silent) {
	auto s = makeSource(10000, 2, [](int64_t f, int c) { return c == 0 ? f / 20000.0 : -f / 20000.0; }, 6000);
	CHECK(s);
	CHECK(s->availableFrames() == 6000);
	CHECK(!s->isComplete());
	CHECK(s->lengthFrames() == 10000);
	CHECK_NEAR(s->sample(0, 4000), 0.2, 1e-4);
	CHECK_NEAR(s->sample(1, 4000), -0.2, 1e-4);
	CHECK(s->sample(0, 7000) == 0);
	CHECK(s->sample(0, -1) == 0);
	s->finish(true);
	CHECK(s->isComplete());
	CHECK(s->lengthFrames() == 6000); // final length is what was decoded
}

TEST(waveform_matches_brute_force_at_all_zoom_levels) {
	std::mt19937 rng(3);
	std::uniform_real_distribution<double> u(-1, 1);
	std::vector<double> noise(300001 * 2);
	for (auto &v : noise) v = u(rng) * u(rng);
	auto s = makeSource(300001, 2, [&](int64_t f, int c) { return noise[size_t(f * 2 + c)]; });
	CHECK(s);
	for (double span : {500.0, 6400.0, 50000.0, 300001.0}) {
		for (int channel : {-1, 0, 1}) {
			const int cols = 97;
			std::vector<float> mins(cols), maxs(cols);
			double start = 1234;
			s->waveform(channel, start, start + span, cols, mins.data(), maxs.data());
			// The pyramid may cover slightly more than a column (bucket rounding) but never less.
			bool contains = true;
			for (int c = 0; c < cols; ++c) {
				double a = start + c * span / cols, b = a + span / cols;
				auto [mn, mx] = bruteMinMax(*s, channel, int64_t(std::ceil(a)), std::min<int64_t>(300001, int64_t(std::floor(b))));
				contains &= mins[size_t(c)] <= mn + 1e-6 && maxs[size_t(c)] >= mx - 1e-6;
			}
			CHECK(contains);
		}
	}
}

TEST(waveform_covers_final_partial_bucket) {
	auto s = makeSource(64 * 10 + 5, 1, [](int64_t f, int) { return f >= 640 ? 0.9 : 0.0; });
	float mn, mx;
	s->waveform(0, 600, 645, 1, &mn, &mx);
	CHECK_NEAR(mx, 0.9, 1e-3);
}

TEST(reopened_cache_has_same_waveform) {
	std::string err;
	std::string path = tempPath("reopen");
	auto s = yavp::Source::create(path, 1, 50000, err);
	std::vector<int16_t> pcm(50000);
	for (size_t i = 0; i < pcm.size(); ++i) pcm[i] = int16_t(10000 * std::sin(i * 0.001) * std::sin(i * 0.37));
	CHECK(s->append(pcm.data(), 50000));
	s->finish(true);
	auto r = yavp::Source::openComplete(path, 1, 50000, err);
	CHECK(r);
	std::vector<float> a1(40), b1(40), a2(40), b2(40);
	s->waveform(0, 0, 50000, 40, a1.data(), b1.data());
	r->waveform(0, 0, 50000, 40, a2.data(), b2.data());
	CHECK(a1 == a2 && b1 == b2);
	CHECK(yavp::Source::openComplete(path, 1, 60000, err) == nullptr); // too short for the claimed length
	std::remove(path.c_str());
}

TEST(silent_source_is_complete_and_uses_no_disk) {
	std::string err, path = tempPath("silent");
	auto s = yavp::Source::createSilent(path, int64_t(sr * 7200), err); // two hours
	CHECK(s);
	CHECK(s->isComplete() && s->lengthFrames() == int64_t(sr * 7200));
	CHECK(s->sample(0, int64_t(sr * 3600)) == 0);
	float mn = 1, mx = -1;
	s->waveform(0, 0, sr * 7200, 1, &mn, &mx);
	CHECK(mn == 0 && mx == 0);
	struct stat st {};
	CHECK(::stat(path.c_str(), &st) == 0 && st.st_blocks * 512 < 1024 * 1024);
	std::remove(path.c_str());
}

TEST(bad_path_reports_error) {
	std::string err;
	CHECK(yavp::Source::create("/nonexistent-dir/x.pcm", 2, 100, err) == nullptr);
	CHECK(!err.empty());
}

TEST(append_beyond_capacity_is_ignored) {
	std::string err;
	auto s = yavp::Source::create(tempPath("cap"), 1, 100, err);
	std::vector<int16_t> pcm(150, 1000);
	CHECK(s->append(pcm.data(), 150));
	CHECK(s->availableFrames() == 100);
	std::remove(tempPath("cap").c_str());
}
