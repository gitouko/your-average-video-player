#include "check.hpp"
#include "spsc_ring.hpp"

#include <thread>

using yavp::SpscRing;

TEST(write_read_wraps_around) {
	SpscRing<int> ring(5);
	int in[4] = {1, 2, 3, 4}, out[5] = {};
	CHECK(ring.write(in, 4) == 4);
	CHECK(ring.read(out, 3) == 3);
	CHECK(out[0] == 1 && out[2] == 3);
	CHECK(ring.write(in, 4) == 4); // wraps
	CHECK(ring.readable() == 5);
	CHECK(ring.read(out, 5) == 5);
	CHECK(out[0] == 4 && out[1] == 1 && out[4] == 4);
}

TEST(full_ring_writes_partially) {
	SpscRing<int> ring(3);
	int in[5] = {1, 2, 3, 4, 5};
	CHECK(ring.write(in, 5) == 3);
	CHECK(ring.writable() == 0);
	CHECK(ring.skip(2) == 2);
	CHECK(ring.write(in + 3, 2) == 2);
	int out[3];
	CHECK(ring.read(out, 3) == 3);
	CHECK(out[0] == 3 && out[1] == 4 && out[2] == 5);
}

TEST(threaded_sequence_is_preserved) {
	SpscRing<uint32_t> ring(1000);
	const uint32_t total = 2000000;
	bool ordered = true;
	std::thread consumer([&] {
		uint32_t expected = 0, buf[257];
		while (expected < total) {
			size_t n = ring.read(buf, 257);
			for (size_t i = 0; i < n; ++i) ordered &= buf[i] == expected++;
		}
	});
	uint32_t next = 0, buf[300];
	while (next < total) {
		uint32_t n = std::min<uint32_t>(300, total - next);
		for (uint32_t i = 0; i < n; ++i) buf[i] = next + i;
		next += uint32_t(ring.write(buf, n));
	}
	consumer.join();
	CHECK(ordered);
}
