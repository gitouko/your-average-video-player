#include "recognizer.hpp"

#include <pocketsphinx.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <sstream>

namespace yavp {

namespace {
double blackman(int i, int n) {
	return 0.42 - 0.5 * std::cos(2 * M_PI * i / (n - 1)) + 0.08 * std::cos(4 * M_PI * i / (n - 1));
}

std::vector<std::string> splitWords(const char *hyp) {
	std::vector<std::string> words;
	if (!hyp) return words;
	std::istringstream in(hyp);
	for (std::string w; in >> w;) {
		// Alternate pronunciations are marked "word(2)"; captions show the word.
		size_t paren = w.find('(');
		if (paren != std::string::npos && paren > 0 && w.back() == ')') w.erase(paren);
		if (!w.empty()) words.push_back(w);
	}
	return words;
}

void appendJsonString(std::string &out, const std::string &s) {
	out += '"';
	for (char c : s) {
		if (c == '"' || c == '\\') { out += '\\'; out += c; }
		else if (static_cast<unsigned char>(c) < 0x20) { char esc[8]; std::snprintf(esc, sizeof esc, "\\u%04x", c); out += esc; }
		else out += c;
	}
	out += '"';
}
} // namespace

Decimator3::Decimator3() {
	const int n = int(taps.size()), mid = n / 2;
	double sum = 0, fc = 7200.0 / 48000;
	std::array<double, 95> t{};
	for (int i = 0; i < n; ++i) {
		double x = i - mid;
		t[size_t(i)] = (x == 0 ? 2 * fc : std::sin(2 * M_PI * fc * x) / (M_PI * x)) * blackman(i, n);
		sum += t[size_t(i)];
	}
	for (int i = 0; i < n; ++i) taps[size_t(i)] = float(t[size_t(i)] / sum);
}

void Decimator3::reset() {
	history.fill(0);
	pos = 0;
	phase = 0;
}

void Decimator3::process(const float *in, size_t n, std::vector<float> &out) {
	const size_t len = history.size();
	for (size_t i = 0; i < n; ++i) {
		history[pos] = in[i];
		pos = (pos + 1) % len;
		if (++phase == 3) {
			phase = 0;
			float acc = 0;
			for (size_t k = 0; k < len; ++k) acc += taps[k] * history[(pos + k) % len];
			out.push_back(acc);
		}
	}
}

FrequencyShifter::FrequencyShifter() {
	for (int i = 0; i < length; ++i) {
		int k = i - length / 2;
		hilbert[size_t(i)] = (k % 2 != 0) ? float(2.0 / (M_PI * k) * blackman(i, length)) : 0.0f;
	}
}

void FrequencyShifter::process(float *samples, size_t n, double shiftHz) {
	const double step = 2 * M_PI * shiftHz / 16000;
	for (size_t s = 0; s < n; ++s) {
		ring[size_t(ringPos)] = samples[s];
		// Analytic signal re + j*im (Hilbert FIR, ring[ringPos] is the newest sample).
		float im = 0;
		for (int k = 0; k < length; ++k) im += hilbert[size_t(k)] * ring[size_t((ringPos - k + length) % length)];
		float re = ring[size_t((ringPos - length / 2 + length) % length)];
		ringPos = (ringPos + 1) % length;
		// Lower sideband: every component moves down by shiftHz (the direction calibrated in Milestone A).
		samples[s] = float(re * std::cos(phase) + im * std::sin(phase));
		phase = std::fmod(phase + step, 2 * M_PI);
	}
}

double inaccuracyShiftHz(double intensity) {
	if (!(intensity > 0)) return 0;
	return 300 * std::pow(std::min(intensity, 1.0), 0.8);
}

std::unique_ptr<Recognizer> Recognizer::create(const std::string &modelDir, std::string &error) {
	std::unique_ptr<Recognizer> r(new Recognizer());
	err_set_loglevel(ERR_ERROR);
	r->config = ps_config_init(nullptr);
	ps_config_set_str(r->config, "hmm", (modelDir + "/en-us").c_str());
	ps_config_set_str(r->config, "lm", (modelDir + "/en-us.lm.bin").c_str());
	ps_config_set_str(r->config, "dict", (modelDir + "/cmudict-en-us.dict").c_str());
	r->decoder = ps_init(r->config);
	if (!r->decoder) { error = "cannot load speech recognition models from " + modelDir; return nullptr; }
	r->initialCmn = ps_get_cmn(r->decoder, FALSE);
	r->endpointer = ps_endpointer_init(0, 0, PS_VAD_LOOSE, 16000, 0);
	if (!r->endpointer) { error = "cannot create speech endpointer"; return nullptr; }
	r->frameSize = ps_endpointer_frame_size(r->endpointer);
	r->buf48.resize(4800);
	r->worker = std::thread([raw = r.get()] { raw->run(); });
	return r;
}

Recognizer::~Recognizer() {
	running.store(false);
	if (worker.joinable()) worker.join();
	if (endpointer) ps_endpointer_free(endpointer);
	if (decoder) ps_free(decoder);
	if (config) ps_config_free(config);
}

void Recognizer::push(const float *mono, int n, int64_t outputFrame) {
	if (n <= 0) return;
	if (breakPending || outputFrame != expectedOutputFrame) {
		Marker m{written, outputFrame};
		if (!markers.push(m)) { dropped.fetch_add(uint64_t(n), std::memory_order_relaxed); return; }
		breakPending = false;
	}
	size_t w = ring.write(mono, size_t(n));
	written += w;
	expectedOutputFrame = outputFrame + int64_t(w);
	if (w < size_t(n)) {
		dropped.fetch_add(uint64_t(size_t(n) - w), std::memory_order_relaxed);
		breakPending = true;
	}
}

void Recognizer::run() {
	uint64_t seenReset = resetSeq.load();
	auto sleep = [](int ms) { std::this_thread::sleep_for(std::chrono::milliseconds(ms)); };
	while (running.load()) {
		uint64_t r = resetSeq.load();
		if (r != seenReset) {
			seenReset = r;
			// Discard queued audio and markers; the next push re-anchors.
			size_t q = ring.readable();
			consumed += ring.skip(q);
			for (Marker m; markers.pop(m);) anchor = m;
			nextMarker.reset();
			resetDecoderState(true);
			std::lock_guard<std::mutex> lock(segmentsMutex);
			segments.clear();
		}
		if (!activeFlag.load()) {
			// Captions switched off: close the open segment and idle without decoding.
			if (inUtterance || !pending16.empty()) handleBreak();
			consumed += ring.skip(ring.readable());
			for (Marker m; markers.pop(m);) anchor = m;
			nextMarker.reset();
			sleep(50);
			continue;
		}
		size_t avail = ring.readable();
		if (avail == 0) { sleep(15); continue; }

		if (!nextMarker) {
			Marker m;
			if (markers.pop(m)) nextMarker = m;
		}
		if (nextMarker && nextMarker->streamIndex <= consumed) {
			handleBreak();
			anchor = *nextMarker;
			nextMarker.reset();
			continue;
		}
		// Far behind real time (slow device, heavy decoding): skip to the latest second of audio.
		if (avail > size_t(sampleRate * 3)) {
			size_t skip = avail - size_t(sampleRate);
			if (nextMarker && nextMarker->streamIndex < consumed + skip) skip = size_t(nextMarker->streamIndex - consumed);
			ring.skip(skip);
			consumed += skip;
			dropped.fetch_add(skip, std::memory_order_relaxed);
			handleBreak();
			anchor = Marker{consumed, int64_t(latestOutputFrame.load() + double(skip))};
			continue;
		}
		size_t n = std::min(avail, buf48.size());
		if (nextMarker) n = std::min<size_t>(n, size_t(nextMarker->streamIndex - consumed));
		n = ring.read(buf48.data(), n);
		processChunk(buf48.data(), n);
	}
}

void Recognizer::processChunk(const float *mono, size_t n) {
	buf16.clear();
	decimator.process(mono, n, buf16);
	double shift = inaccuracyShiftHz(intensity.load());
	if (shift > 0) shifter.process(buf16.data(), buf16.size(), shift);
	for (float v : buf16) pending16.push_back(int16_t(std::lround(std::clamp(v, -1.0f, 1.0f) * 32767)));
	consumed += n;
	latestOutputFrame.store(double(anchor.outputFrame) + double(consumed - anchor.streamIndex));
	size_t used = 0;
	while (pending16.size() - used >= frameSize) {
		feedEndpointer(pending16.data() + used);
		used += frameSize;
	}
	pending16.erase(pending16.begin(), pending16.begin() + ptrdiff_t(used));
}

void Recognizer::feedEndpointer(const int16_t *frame) {
	const int16_t *speech = ps_endpointer_process(endpointer, frame);
	if (!speech) return;
	if (!inUtterance) startUtterance(outputFrameAt16k(ps_endpointer_speech_start(endpointer) * 16000));
	ps_process_raw(decoder, speech, frameSize, FALSE, FALSE);
	utteranceSamples += double(frameSize);
	updatePartial();
	if (!ps_endpointer_in_speech(endpointer)) {
		endUtterance(outputFrameAt16k(ps_endpointer_speech_end(endpointer) * 16000));
	} else if (utteranceSamples >= maxSegmentSeconds * 16000) {
		// Frozen, scrubbed or reversed audio may never pause; keep segments short enough to read.
		double t;
		{
			std::lock_guard<std::mutex> lock(segmentsMutex);
			t = segments.back().start + utteranceSamples * 3;
		}
		endUtterance(t);
		startUtterance(t);
	}
}

void Recognizer::startUtterance(double outputFrame) {
	double x = intensity.load();
	// Live CMN carries statistics between utterances; after a large inaccuracy change the
	// next segment would otherwise inherit statistics from very different audio.
	if (std::abs(x - intensityAtCmnReset) > 0.2) {
		ps_set_cmn(decoder, initialCmn.c_str());
		intensityAtCmnReset = x;
	}
	ps_start_utt(decoder);
	inUtterance = true;
	utteranceSamples = 0;
	lastHyp.clear();
	std::lock_guard<std::mutex> lock(segmentsMutex);
	Segment s;
	s.id = nextSegmentId++;
	s.start = s.end = outputFrame;
	s.updated = latestOutputFrame.load();
	segments.push_back(std::move(s));
	while (segments.size() > 24) segments.pop_front();
}

void Recognizer::updatePartial() {
	const char *hyp = ps_get_hyp(decoder, nullptr);
	std::string h = hyp ? hyp : "";
	std::lock_guard<std::mutex> lock(segmentsMutex);
	if (segments.empty()) return;
	Segment &s = segments.back();
	s.end = s.start + utteranceSamples * 3;
	if (h == lastHyp) return;
	lastHyp = h;
	auto words = splitWords(hyp);
	std::vector<double> changed(words.size());
	for (size_t i = 0; i < words.size(); ++i)
		changed[i] = (i < s.words.size() && s.words[i] == words[i]) ? s.changedAt[i] : latestOutputFrame.load();
	s.words = std::move(words);
	s.changedAt = std::move(changed);
	s.updated = latestOutputFrame.load();
}

void Recognizer::endUtterance(double outputFrame) {
	if (!inUtterance) return;
	ps_end_utt(decoder);
	inUtterance = false;
	lastHyp.clear();
	auto words = splitWords(ps_get_hyp(decoder, nullptr));
	std::lock_guard<std::mutex> lock(segmentsMutex);
	if (segments.empty()) return;
	Segment &s = segments.back();
	if (words.empty()) { segments.pop_back(); return; }
	s.words = std::move(words);
	s.changedAt.assign(s.words.size(), latestOutputFrame.load());
	s.final = true;
	s.end = std::max(s.start, outputFrame);
	s.updated = latestOutputFrame.load();
}

void Recognizer::handleBreak() {
	// Flush speech still inside the endpointer window, then close the segment.
	size_t remaining = 0;
	const int16_t *tail = ps_endpointer_end_stream(endpointer, pending16.data(), pending16.size(), &remaining);
	if (tail && remaining > 0) {
		if (!inUtterance) startUtterance(outputFrameAt16k(ps_endpointer_speech_start(endpointer) * 16000));
		ps_process_raw(decoder, tail, remaining, FALSE, FALSE);
		utteranceSamples += double(remaining);
	}
	endUtterance(latestOutputFrame.load());
	resetDecoderState(false);
}

void Recognizer::resetDecoderState(bool resetCmn) {
	if (inUtterance) { ps_end_utt(decoder); inUtterance = false; }
	ps_endpointer_free(endpointer);
	endpointer = ps_endpointer_init(0, 0, PS_VAD_LOOSE, 16000, 0);
	decimator.reset();
	pending16.clear();
	lastHyp.clear();
	if (resetCmn) {
		ps_set_cmn(decoder, initialCmn.c_str());
		intensityAtCmnReset = intensity.load();
	}
}

std::string Recognizer::snapshotJson() {
	std::lock_guard<std::mutex> lock(segmentsMutex);
	const double now = latestOutputFrame.load();
	std::string out;
	out.reserve(256 + segments.size() * 128);
	char num[96];
	std::snprintf(num, sizeof num, "{\"now\":%.4f,\"dropped\":%llu,\"segments\":[", now / sampleRate, (unsigned long long)dropped.load());
	out += num;
	bool firstSegment = true;
	for (const Segment &s : segments) {
		if (s.words.empty()) continue;
		if (!firstSegment) out += ',';
		firstSegment = false;
		std::snprintf(num, sizeof num, "{\"id\":%llu,\"final\":%s,\"start\":%.4f,\"end\":%.4f,\"updated\":%.4f,\"words\":[",
		              (unsigned long long)s.id, s.final ? "true" : "false", s.start / sampleRate, s.end / sampleRate, s.updated / sampleRate);
		out += num;
		for (size_t i = 0; i < s.words.size(); ++i) {
			if (i) out += ',';
			bool stable = s.final || now - s.changedAt[i] >= stableSeconds * sampleRate;
			out += "{\"text\":";
			appendJsonString(out, s.words[i]);
			out += stable ? ",\"stable\":true}" : ",\"stable\":false}";
		}
		out += "]}";
	}
	out += "]}";
	return out;
}

} // namespace yavp
