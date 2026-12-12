#include "check.hpp"
#include "helpers.hpp"
#include "yavp_core.h"

using namespace test;

namespace {
// Two-tone source: 300 Hz in the first 5 s, 600 Hz after, so output frequency reveals position.
std::string writeTwoToneCache() {
	std::string path = tempPath("export.pcm");
	char err[256];
	yavp_source *s = yavp_source_create(path.c_str(), 2, int64_t(sr * 10), err, sizeof err);
	std::vector<int16_t> pcm(size_t(sr * 10) * 2);
	for (size_t f = 0; f < size_t(sr * 10); ++f) {
		double hz = f < size_t(sr * 5) ? 300 : 600;
		pcm[2 * f] = pcm[2 * f + 1] = int16_t(16000 * std::sin(2 * M_PI * hz * double(f) / sr));
	}
	yavp_source_append(s, pcm.data(), int64_t(sr * 10));
	yavp_source_finish(s, true);
	yavp_source_release(s);
	return path;
}

std::vector<float> renderAll(yavp_export *e, int chunk) {
	std::vector<float> out, l(static_cast<size_t>(chunk)), r(static_cast<size_t>(chunk));
	for (int n; (n = yavp_export_render(e, l.data(), r.data(), chunk)) > 0;) out.insert(out.end(), l.begin(), l.begin() + n);
	return out;
}
} // namespace

TEST(export_length_and_start_position) {
	std::string path = writeTwoToneCache();
	char err[256];
	yavp_source *s = yavp_source_open_complete(path.c_str(), 2, int64_t(sr * 10), err, sizeof err);
	CHECK(s);
	// Forward at 2x from 4 s to 8 s: starts in the 300 Hz half, ends in the 600 Hz half.
	yavp_export *e = yavp_export_create(s, sr * 4, sr * 8, 2, 0, YAVP_PITCH_INDEPENDENT, YAVP_CHANNELS_STEREO, err, sizeof err);
	CHECK(e);
	CHECK(yavp_export_total_frames(e) == int64_t(sr * 2));
	auto out = renderAll(e, 4096);
	CHECK(out.size() == size_t(sr * 2));
	CHECK_NEAR(measureFrequency(out, 1000, size_t(sr * 0.4)), 300, 3);
	CHECK_NEAR(measureFrequency(out, size_t(sr * 0.6), size_t(sr * 1.9)), 600, 3);
	yavp_export_destroy(e);

	// Reverse from 8 s to 4 s at 1x with +12 semitones: starts at 600 Hz -> 1200 Hz.
	e = yavp_export_create(s, sr * 4, sr * 8, -1, 12, YAVP_PITCH_INDEPENDENT, YAVP_CHANNELS_STEREO, err, sizeof err);
	out = renderAll(e, 1000);
	CHECK(out.size() == size_t(sr * 4));
	CHECK_NEAR(measureFrequency(out, 1000, size_t(sr * 2.5)), 1200, 5);
	CHECK_NEAR(measureFrequency(out, size_t(sr * 3.3), size_t(sr * 3.9)), 600, 5);
	yavp_export_destroy(e);
	yavp_source_release(s);
	std::remove(path.c_str());
}

TEST(export_output_does_not_depend_on_chunk_size) {
	std::string path = writeTwoToneCache();
	char err[256];
	yavp_source *s = yavp_source_open_complete(path.c_str(), 2, int64_t(sr * 10), err, sizeof err);
	auto make = [&] { return yavp_export_create(s, sr * 1, sr * 3, 0.7, -5, YAVP_PITCH_VARISPEED, YAVP_CHANNELS_MONO, err, sizeof err); };
	yavp_export *a = make(), *b = make();
	auto x = renderAll(a, 4096), y = renderAll(b, 97);
	CHECK(x == y);
	yavp_export_destroy(a);
	yavp_export_destroy(b);
	yavp_source_release(s);
	std::remove(path.c_str());
}

TEST(invalid_exports_are_rejected) {
	std::string path = writeTwoToneCache();
	char err[256] = {};
	yavp_source *s = yavp_source_open_complete(path.c_str(), 2, int64_t(sr * 10), err, sizeof err);
	CHECK(yavp_export_create(s, sr, sr, 1, 0, 0, 0, err, sizeof err) == nullptr);
	CHECK(err[0] != 0);
	CHECK(yavp_export_create(s, 0, sr, 0, 0, 0, 0, err, sizeof err) == nullptr);
	CHECK(yavp_export_create(nullptr, 0, sr, 1, 0, 0, 0, err, sizeof err) == nullptr);
	yavp_source_release(s);
	std::remove(path.c_str());
}
