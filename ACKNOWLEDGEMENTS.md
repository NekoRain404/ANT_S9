# Acknowledgements and third-party references

Thank you to the maintainers and contributors of these projects for sharing
useful Antminer S9 board references and development examples:

- [AtlANTian](https://github.com/BlackF1re/atlantian) — consulted for the
  S9 board hardware contract and pin-mapping reference. The related device-tree
  source in this repository is marked `GPL-2.0-only`; this project preserves
  that licensing and acknowledges AtlANTian here.
- [S9miner_sample](https://github.com/KarolNi/S9miner_sample) — consulted for
  the board's example Vivado projects and early bring-up ideas. No files from
  that repository are included here.
- [RedPitaya-4ch-logic](https://github.com/DrKazlou/RedPitaya-4ch-logic) —
  architectural reference for FPGA-triggered acquisition, DDR transfer and web
  waveform viewing. No upstream RTL, C or web code was copied.

The web analysis workbench also draws interaction ideas from these open-source
projects. The new browser code and the example trace were written independently;
none of the applications or their protocol-decoder code is bundled.

- [sigrok PulseView](https://sigrok.org/doc/pulseview/unstable/manual.html) —
  A/B markers and protocol annotations aligned to the sample timeline.
- [DreamSourceLab DSView](https://github.com/DreamSourceLab/DSView) —
  event-oriented diagnosis and measurements from captured signals.
- [gusmanb/LogicAnalyzer](https://github.com/gusmanb/LogicAnalyzer) —
  named channels, configurable decoders, and portable captures.
- [WaveDrom](https://github.com/wavedrom/wavedrom) — readable digital timing
  diagrams and labels beside signal lanes.

The locally downloaded reference trees and board schematics are intentionally
not included in this repository. Please consult each upstream project for its
own notices and licensing terms.
