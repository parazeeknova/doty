"""Build a minimum-phase FIR for the FX707ZM's stereo speaker correction."""

import sys
import wave

import numpy as np


RATE = 48_000
LENGTH = 4096

# USB_VID_0B05_PID_6205.xml, internal_speaker at 48 kHz.
# Dynamic and Music share the same tuning-vlldp optimizer curve on both channels.
FREQUENCIES = [
    47, 141, 234, 328, 469, 656, 844, 1031, 1313, 1688,
    2250, 3000, 3750, 4688, 5813, 7125, 9000, 11250, 13875, 19688,
]
GAINS_Q4 = [
    0, 0, 0, 50, 19, 72, 72, 75, 29, 112,
    29, 43, 0, 69, 118, 50, 62, 115, 115, 118,
]


def speaker_ir():
    """Match the interpolated response with unity at its loudest bands."""
    bins = np.fft.rfftfreq(LENGTH, 1 / RATE)
    gains_db = (np.array(GAINS_Q4) - max(GAINS_Q4)) / 16
    response_db = np.interp(
        np.log(np.maximum(bins, FREQUENCIES[0])), np.log(FREQUENCIES), gains_db
    )
    log_magnitude = response_db * (np.log(10) / 20)

    # Fold the negative-time real cepstrum onto the positive-time half.
    cepstrum = np.fft.irfft(log_magnitude)
    cepstrum[1:LENGTH // 2] *= 2
    cepstrum[LENGTH // 2 + 1:] = 0
    return np.fft.irfft(np.exp(np.fft.rfft(cepstrum)))


def main(path):
    # libsndfile reads 32-bit PCM as normalized floats.
    samples = np.rint(speaker_ir() * (2**31 - 1)).astype("<i4")
    with wave.open(path, "wb") as output:
        output.setparams((1, 4, RATE, 0, "NONE", "not compressed"))
        output.writeframes(samples.tobytes())


if __name__ == "__main__":
    main(sys.argv[1])
