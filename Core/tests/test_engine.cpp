#include "check.hpp"
#include "helpers.hpp"
#include "traversal_engine.hpp"

using namespace test;
using yavp::TraversalEngine;

namespace {
constexpr int block = 256;

std::vector<float> renderLeft(TraversalEngine &e, double seconds, const std::function<void(double)> &script = {}) {
	size_t total = size_t(seconds * sr) / block * block;
	std::vector<float> l(total), r(total);
	for (size_t i = 0; i < total; i += block) {
		if (script) script(double(i) / sr);
		e.render(l.data() + i, r.data() + i, block);
	}
	return l;
}
} // namespace

TEST(position_advances_by_speed_times_frames) {
	TraversalEngine e(sr, block);
	e.setSource(sineSource(440, 30));
	e.seekTo(sr * 10);
	for (double speed : {1.0, 2.5, -1.0, -10.0, 0.25}) {
		e.setSpeed(speed);
		double before = e.position();
		std::vector<float> l(block), r(block);
		for (int i = 0; i < 20; ++i) e.render(l.data(), r.data(), block);
		CHECK_NEAR(e.position() - before, speed * block * 20, 1e-6);
	}
}

TEST(independent_pitch_is_accurate_while_moving) {
	for (double speed : {1.0, -1.0, 4.0}) {
		for (double st : {0.0, 7.0, 12.0, -12.0}) {
			TraversalEngine e(sr, block);
			e.setSource(sineSource(440, 60));
			e.seekTo(sr * 30);
			e.setSpeed(speed);
			e.setPitchSemitones(st);
			auto l = renderLeft(e, 3);
			double f = measureFrequency(l, size_t(sr), size_t(3 * sr) - 1);
			CHECK_NEAR(cents(f, 440 * std::pow(2, st / 12)), 0, 20);
		}
	}
}

TEST(zero_speed_freeze_holds_pitch_and_level) {
	// Regression for the Signalsmith 1.4.0 freeze defect (patched in ThirdParty).
	for (double st : {0.0, 12.0, -7.0}) {
		TraversalEngine e(sr, block);
		e.setSource(sineSource(440, 20));
		e.seekTo(sr * 5);
		e.setPitchSemitones(st);
		auto l = renderLeft(e, 8, [&](double t) { e.setSpeed(t < 1 ? 1 : 0); });
		double before = e.position();
		double f = measureFrequency(l, size_t(2 * sr), size_t(8 * sr) - 1);
		CHECK_NEAR(cents(f, 440 * std::pow(2, st / 12)), 0, st == 0 ? 1 : 25);
		std::vector<double> levels;
		for (int k = 2; k < 8; ++k) levels.push_back(rms(l, size_t(k * sr), size_t((k + 1) * sr)));
		auto [lo, hi] = std::minmax_element(levels.begin(), levels.end());
		CHECK(*lo > 0.2 && *hi / *lo < 1.05);
		std::vector<float> r(block), tmp(block);
		e.render(tmp.data(), r.data(), block);
		CHECK(e.position() == before);
	}
}

TEST(loop_wraps_in_both_directions) {
	TraversalEngine e(sr, block);
	e.setSource(sineSource(300, 20));
	e.seekTo(sr * 5);
	e.setLoop(true, sr * 5, sr * 6);
	bool inside = true;
	renderLeft(e, 4, [&](double t) {
		e.setSpeed(t < 2 ? 1.7 : -2.3);
		inside &= e.position() >= sr * 5 - 1 && e.position() <= sr * 6 + 1;
	});
	CHECK(inside);
}

TEST(boundary_is_reported_at_media_end_and_start) {
	TraversalEngine e(sr, block);
	e.setSource(sineSource(300, 2));
	e.seekTo(sr * 2 - 100);
	std::vector<float> l(block), r(block);
	e.render(l.data(), r.data(), block);
	CHECK(e.hitBoundary());
	CHECK(e.position() == sr * 2);
	e.setSpeed(-1);
	e.seekTo(50);
	e.render(l.data(), r.data(), block);
	CHECK(e.hitBoundary());
	CHECK(e.position() == 0);
}

TEST(varispeed_derives_pitch_from_speed_and_holds_it_at_zero) {
	TraversalEngine e(sr, block);
	e.setSource(sineSource(440, 60));
	e.seekTo(sr * 30);
	e.setMode(yavp::PitchMode::varispeed);
	e.setSpeed(2);
	auto l = renderLeft(e, 2);
	CHECK_NEAR(e.effectiveSemitones(), 12, 1e-9);
	CHECK_NEAR(cents(measureFrequency(l, size_t(sr / 2), l.size() - 1), 880), 0, 10);
	e.setSpeed(-0.5);
	renderLeft(e, 0.1);
	CHECK_NEAR(e.effectiveSemitones(), -12, 1e-9);
	e.setSpeed(0);
	renderLeft(e, 0.1);
	CHECK_NEAR(e.effectiveSemitones(), -12, 1e-9); // held, log2(0) never taken
	e.setPitchSemitones(3);
	renderLeft(e, 0.01);
	CHECK_NEAR(e.effectiveSemitones(), -9, 1e-9);
	e.setSpeed(10);
	renderLeft(e, 0.01);
	CHECK_NEAR(e.effectiveSemitones(), 3 + 12 * std::log2(10.0), 1e-9); // beyond +/-36: not truncated
}

TEST(channel_modes_route_channels) {
	auto src = makeSource(int64_t(sr * 4), 2, [](int64_t f, int c) { return c == 0 ? 0.5 * std::sin(f * 0.05) : 0.0; });
	for (auto [mode, expectLeft, expectRight] : {std::tuple{yavp::ChannelMode::stereo, true, false}, std::tuple{yavp::ChannelMode::left, true, true},
	                                             std::tuple{yavp::ChannelMode::right, false, false}, std::tuple{yavp::ChannelMode::mono, true, true}}) {
		TraversalEngine e(sr, block);
		e.setSource(src);
		e.setChannelMode(mode);
		std::vector<float> l(size_t{187 * block}), r(size_t{187 * block});
		for (size_t i = 0; i < l.size(); i += block) e.render(l.data() + i, r.data() + i, block);
		CHECK((rms(l, 12000, l.size()) > 0.05) == expectLeft);
		CHECK((rms(r, 12000, r.size()) > 0.05) == expectRight);
	}
}

TEST(reading_undecoded_audio_reports_starving) {
	TraversalEngine e(sr, block);
	e.setSource(makeSource(int64_t(sr * 10), 1, [](int64_t f, int) { return 0.3 * std::sin(f * 0.03); }, int64_t(sr * 2)));
	e.seekTo(sr * 5);
	std::vector<float> l(block), r(block);
	e.render(l.data(), r.data(), block);
	CHECK(e.starved());
	CHECK(!e.hitBoundary());
}

TEST(scrubbing_tracks_the_gesture) {
	TraversalEngine e(sr, block);
	e.setSource(sineSource(300, 30));
	e.seekTo(sr * 10);
	e.scrubTo(sr * 12);
	renderLeft(e, 0.2);
	CHECK_NEAR(e.position(), sr * 12, sr * 0.001);
	CHECK(e.isScrubbing());
	// Holding still is a freeze: audible, not moving.
	double held = e.position();
	auto l = renderLeft(e, 0.5);
	CHECK(rms(l, 0, l.size()) > 0.1);
	CHECK_NEAR(e.position(), held, sr * 0.001);
	e.releaseScrub();
	e.setSpeed(1);
	renderLeft(e, 0.1);
	CHECK(e.position() > held);
}

TEST(invalid_parameters_are_ignored_or_clamped) {
	TraversalEngine e(sr, block);
	e.setSource(sineSource(300, 5));
	e.setSpeed(NAN);
	e.setPitchSemitones(INFINITY);
	e.seekTo(NAN);
	e.setSpeed(50);
	std::vector<float> l(block), r(block);
	e.render(l.data(), r.data(), block);
	CHECK_NEAR(e.position(), 10.0 * block, 1e-9);
	e.setPitchSemitones(100);
	e.render(l.data(), r.data(), block);
	CHECK_NEAR(e.effectiveSemitones(), 36, 1e-9);
	for (float v : l) CHECK(std::isfinite(v));
}
