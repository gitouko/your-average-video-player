"""Write a patched copy of signalsmith-stretch.h (1.4.0) that supports a stable zero-speed freeze.

usage: make_patched_stretch.py <upstream signalsmith-stretch.h> <output header>

Upstream behaviour when process() receives no new input (inputSamples == 0):
  1. The stretch ratio is treated as infinite, so cross-bin phase relations are randomised
     (maxCleanStretch) and the frozen tone's pitch and level wander.
  2. prevInput was overwritten with input at the end of the last analysed block, so the
     per-bin phase advance becomes zero; every frame repeats and the output pitch snaps to
     multiples of sampleRate / interval.
The patch treats a frozen block as unstretched (time factor 1), keeps the last real per-bin
phase advance (devTwist) and keeps rotating output phases by the bin-centre frequency.
Moving playback is unchanged.
"""
import sys

src = open(sys.argv[1]).read()


def replace(old, new):
    global src
    assert src.count(old) == 1, old
    src = src.replace(old, new)


replace("		Complex input, prevInput{0};\n		Complex output{0};",
        "		Complex input, prevInput{0};\n		Complex output{0};\n		Complex devTwist{0}; // last real phase advance relative to the bin centre (freeze)")

replace("				blockProcess.timeFactor = didSeek ? seekTimeFactor : stft.defaultInterval()/static_cast<Sample>(std::max(1, inputInterval));",
        "				blockProcess.timeFactor = didSeek ? seekTimeFactor : stft.defaultInterval()/static_cast<Sample>(std::max(1, inputInterval));\n"
        "				if (!blockProcess.newSpectrum) blockProcess.timeFactor = 1; // frozen: phase relations of an unstretched block")

replace("		seekTimeFactor = (playbackRate*stft.defaultInterval() > 1) ? 1/playbackRate : stft.defaultInterval();",
        "		seekTimeFactor = (playbackRate*stft.defaultInterval() > 1) ? 1/playbackRate : 1;")

replace("		if (blockProcess.newSpectrum) processSpectrumSteps += channels;\n",
        "		processSpectrumSteps += channels; // bin-centre phase rotation (also while frozen)\n")

replace("""		if (blockProcess.newSpectrum) {
			if (step < size_t(channels)) {""",
        """		{
			if (step < size_t(channels)) {""")
replace("					bin.prevInput = _impl::mul(bin.prevInput, rot);",
        "					if (blockProcess.newSpectrum) bin.prevInput = _impl::mul(bin.prevInput, rot);")

replace("""				Complex prevInput = getFractional<&Band::prevInput>(c, lowIndex, fracIndex);
				Complex freqTwist = _impl::mul<true>(prediction.input, prevInput);""",
        """				Complex freqTwist;
				if (blockProcess.newSpectrum) {
					Complex prevInput = getFractional<&Band::prevInput>(c, lowIndex, fracIndex);
					freqTwist = _impl::mul<true>(prediction.input, prevInput);
				} else {
					freqTwist = getFractional<&Band::devTwist>(c, lowIndex, fracIndex);
				}""")

replace("""				for (auto &bin : _channelBands) {
					bin.prevInput = bin.input;
				}""",
        """				for (auto &bin : _channelBands) {
					bin.devTwist = _impl::mul<true>(bin.input, bin.prevInput);
					bin.prevInput = bin.input;
				}""")

open(sys.argv[2], "w").write(src)
