# 6710-RTL

## FFT interface

The FFT is a synchronous, forward radix-2 transform. `BLOCK_SIZE_POWER` sets
the number of complex samples to `2**BLOCK_SIZE_POWER` (default: 256). The
supported minimum is 3, matching the twiddle LUT. Each component is a signed
two's-complement fixed-point word with `DECIMAL_WIDTH` fractional bits and
`INTEGER_WIDTH` integer bits including the sign (defaults: 8 and 8).

`rst` is synchronous and aborts any transaction. All interface signals use
`clk`; the serial stream is not UART or I2S and has no baud-rate generator,
start bits, or backpressure. The sender and receiver must share the clock.

* When `input_ready` is high, assert `begin_input` for a rising edge. Starting
  with the **next** rising edge, supply one input bit per clock, MSB first:
  real then imaginary, for each sample in natural order. Send exactly
  `2 * BLOCK_SIZE * WIDTH` consecutive bits.
* Once processing completes, `output_ready` is high. To read the result, assert
  `begin_output` for a rising edge while `output_ready` is high and
  `begin_input` is low. The first output bit is driven immediately after the
  next rising edge and may be sampled on the following rising edge. Subsequent
  bits follow on every clock, MSB first, with real and imaginary words
  interleaved in natural frequency-bin order. There are exactly
  `2 * BLOCK_SIZE * WIDTH` bits; `data_out` is zero when not transmitting.
* While results are waiting, `input_ready` is also high. Starting a new input
  block instead discards the unread result. If both begin signals are high,
  input takes priority. Start requests when the respective ready signal is low
  are ignored. After the last output word is loaded, `input_ready` can rise
  while its final bits are still being transmitted.

Arithmetic wraps on overflow; there is no per-stage scaling, saturation, or
overflow flag. Input magnitudes must leave enough headroom for growth across
the FFT. Each twiddle is a signed Q1.(WIDTH-1) approximation, and each
fixed-point product is truncated before the butterfly additions. Truncation
errors can accumulate across a block, particularly for very small input values.

Run `make test` for component and end-to-end simulations. The FFT tests
compare 8-, 16-, and 256-point serial transactions against a direct DFT and
a bit-exact reference. Each size includes a real sine wave at every integer
bin frequency and 128 reproducible blocks of complex random noise. Protocol
edge cases are also exercised with 8- and 16-bit words by `make protocol`.
The sample memory uses asynchronous reads; FPGA memory inference should be
checked for the target toolchain.

## Project Gate-Level Netlist

The production synthesis top is fft, using its default 256-point Q8.8
configuration. The flow requires Cadence Genus, ModelSim/Questa, and the
course TSMC180 standard-cell library.

### RTL waveform in ModelSim

Connect to CADE with X11 forwarding, change to the repository root, and
launch ModelSim:

    ssh -Y cade
    cd ~/path/to/6710-RTL
    vsim

In the ModelSim Transcript pane, run:

    do testing/modelsim_rtl.do

The script compiles the RTL and fft_gate_tb, starts the simulation, and adds
the concise interface and self-checking signals to the Wave window. Enter
246 us in the Run Length field and click Run. The test completes at about
245.83 us, then prints its PASS message in the Transcript.

Select Wave > Zoom > Zoom Full to review the entire transaction. At this
scale, the clock and serial input are compressed and can appear solid. For a
readable screenshot, use the zoom-range tool to select roughly 164 us through
166 us, where serialized output data is active. During a word transfer,
received_word can show a partial word while expected_word still holds the
previous completed word; that is expected, not a mismatch.

The testbench sends x[0] = 1.0 + j0, verifies all 512 serialized output
words, and prints a PASS line when the RTL is correct.

### Gate-level netlist and waveform in ModelSim

First synthesize the production RTL on CADE:

    cd ~/path/to/6710-RTL/genus
    genus -f SCRIPTS/synthesis.tcl

The script reads the RTL from ../src/, applies the one-line 20 ns clock
constraint in SDC/fft.sdc, and writes a timestamped mapped netlist to
outputs_*/fft_m.v. The matching timing, area, power, and other reports are
written to reports_*/.

Return to the repository root, launch ModelSim, and run:

    do testing/modelsim_gate.do

The script automatically selects the newest outputs_*/fft_m.v, compiles it
with the same testbench, and adds the same Wave signals. It also compiles the
required behavioral standard-cell models from:

    /research/ece/lnis-teaching/Designkits/tsmc180nm/full_custom_lib/verilog/sclib_tsmc180.v

Run for 246 us and capture the same 164 us through 166 us output interval.
Confirm the FFT_GATE_TEST_PASS message appears in the Transcript before
taking the screenshot.
Do not add the full gate hierarchy recursively to the Wave window; the helper
script already adds the top-level transaction and checker signals needed for a
legible capture. The proprietary PDK library itself must not be copied into
the repository or submission.

## FFT place and route on CADE

Make sure the CADE checkout has your latest changes. The FFT Innovus
configuration uses the tracked `innovus/HDL/GATE/fft_top_m.v`,
`innovus/SDC/fft_top_m.sdc`, and `innovus/SCRIPTS/place_io_fft.io`.
The mapped netlist includes the corner, VDD, and VSS pads. You can
generate the GDS from these inputs without rerunning Genus. If you
regenerate the netlist, check that those pads are present in
`module fft_top` before import.

Connect with X11 forwarding and launch Innovus from the `innovus/`
directory. Source the course environment from the repository root in
`tcsh`.

```sh
ssh -Y cade
cd ~/path/to/6710-RTL
tcsh
source setup_env.sh
cd innovus
innovus
```

In the Innovus console, load the script and run import and floorplanning.

```tcl
source SCRIPTS/place_route.tcl
do_steps 1 2
```

Confirm Innovus loaded `fft_top` and the pads are on the expected sides.
Run `dbGet top.fplan.box` and confirm it returns `0.0 0.0 1500.0 1500.0`
in micrometers. Then continue in the same Innovus session through export.

```tcl
do_steps 3 13
```

Start at step 1 in a fresh session. Step 0 clears the loaded design.
Step 13 generates `innovus/GDS/fft_top.gds` and
`innovus/HDL/PLACED/fft_top_placed_virtuoso.v`.
Review the antenna, geometry and connectivity reports in `innovus/RPT`
and the final setup and hold reports under `innovus/RPT/setup` and
`innovus/RPT/hold` before tapeout.

## FFT tapeout on CADE

After Innovus export, return to the repository root in your CADE shell
(`cd ..` if you are in `innovus/`). If you opened a fresh shell, enter
`tcsh` and run `source setup_env.sh` from the repository root.
The tapeout flow uses `innovus/GDS/fft_top.gds`,
`innovus/HDL/PLACED/fft_top_placed_virtuoso.v`, and the course
`$pdk_dir/tsmc18/tsmc18.layermap`. The import and Calibre checks run from
the shell without an X11 connection.

1. **Import the layout and run the pad checks.**

   ```sh
   python3 virtuoso/tapeout.py import && python3 virtuoso/tapeout.py check-pads
   ```

   `check-pads` adds VDD and VSS pins and labels on `METAL6 pin` at the
   two supply pads. It builds the LVS source from a copy of the placed
   Verilog and the course cell schematics. That copy exposes VDD and VSS
   as ports and omits the device-free corner cells from the source
   netlist. The corner geometry is included in the layout checks.
   Check `pads/drc.summary` for zero results and `lvs/lvs.report` for
   `CORRECT` in the printed run directory. To inspect the pins, open
   `fft_top/fft_top/layout` in Virtuoso from `build/tapeout/`.
   To check the same layout again, rerun `check-pads`. For a fresh Innovus
   export, use a new `--work` directory for each tapeout command.

2. **Add the sealring.** Run from the repo root after the pad checks pass.

   ```sh
   python3 virtuoso/tapeout.py seal
   ```

   `seal` places the course sealring and connects it to the left-side
   VSS pad on `METAL6 dummy` per the tapeout guide §9. It copies the port
   labels into the sealed cell so Calibre can read them at the top level.

3. **Fill and verify.**

   ```sh
   python3 virtuoso/tapeout.py fill
   python3 virtuoso/tapeout.py verify
   ```

   Fill imports both Calibre outputs, removes four isolated Metal 6
   dummy tiles flagged by full-chip DRC for this floorplan, and assembles
   `fft_top/fft_top_final/layout`. Inspect dummy-layer alignment. If
   DRC or LVS fails, use the reports to fix the layout and rerun
   `verify`. If you need to regenerate fill, use
   `fill --cell fft_top_final_v2` and use the same `--cell` with
   `verify`.

4. **Submit the checked GDS.** Review the full-chip DRC summary and LVS
   report, then copy the `layout.gds` printed by the passing `verify`
   run to the required `name1_name2_name3_name4_.gds` filename. Upload
   that copy to Canvas.

Each command prints its run directory under `build/tapeout/`, where the
logs and generated runsets are saved. The runner needs Python 3.9+ and
the campus Virtuoso, Calibre, and TSMC 180 nm setup.
