#import "@preview/charged-ieee:0.1.4": ieee


#show: ieee.with(
  title: [Hardware Fast Fourier Transform],
  abstract: [
    We implemented the Cooley-Tukey FFT algorithm on a block size of 512 with 16-bit Q8.8 fixed point numbers. The simulated area required approximately $1.3 "mm"^2$, which puts us comfortably under the $2.25 "mm"^2$ area requirement, allowing us to reduce the density of the chip to avoid potential DRC violations. The design runs at 50 MHz and consumes 13 mW of power.
  ],
  authors: (
    (
      name: "Dallin Hoyt",
      department: [Computer Engineering],
      organization: [University of Utah],
      location: [Salt Lake City, Utah, United States],
      email: "u0958195@utah.edu",
    ),
    (
      name: "Henry Zheng",
      department: [Computer Science],
      organization: [University of Utah],
      location: [Salt Lake City, Utah, United States],
      email: "u1340759@utah.edu",
    ),
  ),
  index-terms: ("Fast Fourier Transform", "VLSI"),
  bibliography: bibliography("refs.bib"),
)

#show math.equation.where(block: false): set math.frac(style: "skewed")
#show figure.caption: set align(center)

= Introduction

A Fourier transform is a mathematical operation that transforms a function of time into a function of frequency. The discrete Fourier transform (DFT) is a specific type of Fourier transform that operates on discrete signals, which are sequences of values that are sampled at regular intervals. The DFT is widely used in many applications, including signal processing, image processing, and communications.

The Fast Fourier Transform (FFT) is an efficient algorithm for computing the DFT, discovered by Cooley and Tukey in 1965 @cooley_tukey_1965. A naive implementation of the DFT has a time complexity of $O(n^2)$, where $n$ is the number of samples in the input signal (the _block size_). The FFT reduces this time complexity to $O(n log n)$, making it much faster for large input sizes.

= Motivation

One of the members of the team (Dallin Hoyt) has a background in signal processing and has worked with Fourier transforms in the past. All members of the team enjoyed working with mathematics and algorithms, so the FFT was a natural choice for a project. The team also wanted to implement a well-known algorithm in hardware, and the FFT is a widely used algorithm with many applications. This allowed the project to be verified very easily by checking the output of the hardware implementation against a known correct software implementation of the FFT in Python.

This project obviously did not yield the fastest or the most efficient FFT implementation, but it was a good learning experience for the team to implement a well-known algorithm in hardware and to learn about the design flow for VLSI.

= Related Work

There are several well-known FFT implementations in hardware already. We chose not to use any of these implementations as a reference for our design, as we wanted the experience of designing the hardware ourselves. The primary reference we used for our design was the original paper by Cooley and Tukey, as well as the Wikipedia page for the FFT algorithm.

Nevertheless, we'll cite some related work here for completeness.

Vanmathi et al @vanmathi_et_al_2014 present an implementation of the FFT algorithm for FPGAs. Their implementation, however, uses IEEE floating point numbers, which are much more space intensive. They reduce space by using a block size of 16, while our design supports a block size of 512. Additionally, their design is synthesized for an FPGA, while our design is synthesized for an ASIC.

Le Huy et al @le_huy_et_al_2017 present an implementation of the FFT algorithm for ASICs. Their design is asynchronous, while ours is synchronous. They also only support a block size of 8, while our design supports a block size of 512.

Zheng et al @zheng_et_al_2021 present an implementation of the FFT algorithm for ASICs. Their design, notably, supports arbitrary block size, while we fix our block size at 512. They run at a clock frequency of 100 MHz, while our design runs at 50 MHz. However, because their design runs on a RISC-V core, it uses a significant amount of area and power to run the FFT operation. They require, for example, 2.016 W of power, while our design only requires 13 mW.

= Block Level Design

#figure(
  image("block_diagram.png"),
  caption: "Block diagram of the FFT implementation",
  placement: top,
  scope: "parent",
)

Our system implements a single butterfly unit in order to perform the FFT algorithm sequentially which trades off speed in order to save on space and die complexity. This butterfly unit receives input from two registers and a lookup table for our $sin$ and $cos$ values.

The lookup table is implemented by hard coding $N/4$ samples of the first sin on the range $[0, pi/2]$, where $N$ is the block size. It uses symmetries for the rest of the $sin$ values, and a phase shift for the $cos$ values.

A memory of $N$ samples is used to hold the signal and intermediate values during processing. Each sample is complex, so the memory stores $2N$ 16-bit words with the real and imaginary parts interleaved. The memory has a single read/write port, so the butterfly unit cannot fetch both of its operands at once. Instead, four holding registers (`a_real`, `a_imag`, `b_real`, and `b_imag`) sit between the memory and the butterfly unit. The data from memory is loaded into these registers one word per cycle, and the address low bit selects whether a word goes to the real or imaginary register.

The butterfly unit itself is purely combinational. It multiplies $b$ by the twiddle factor $W = cos + j sin$ from the lookup table using four fixed point multipliers, combines the products with an adder and a subtractor to form $q = b W$, and then outputs $a + q$ and $a - q$. The lookup table coefficients are Q1.15 while the samples are Q8.8, so each multiplier takes the product and keeps only the bits that line up with the sample's binary point. The 16-bit width means we do not need any extra scaling logic, but it also means intermediate values can overflow if the input signal is too large.

A controller, implemented as a finite state machine, sequences the whole system. It has an idle state, an input state, an output state, and a done state, along with eight states for each butterfly operation: four to load `a_real`, `a_imag`, `b_real`, and `b_imag` from memory, and four to write `sum_real`, `sum_imag`, `diff_real`, and `diff_imag` back. A multiplexer in front of the memory write port selects between the incoming data and these four butterfly outputs. Since each butterfly takes eight cycles, an FFT of block size $N$ takes $8 (N / 2) log_2 N$ cycles, which is easily fast enough at 50 MHz.

The controller uses two counters to walk through the algorithm: a stage counter that runs from $0$ to $log_2 N - 1$, and a pair counter that runs through the $N / 2$ butterflies in each stage. These are fed into a `transform_indexer` module, which is purely combinational and produces the memory index of the top and bottom inputs and the twiddle factor angle for the current butterfly. The top index is built by rotating the bits of the pair counter, and the bottom index is the top index with a single bit set, which is how the in-place decimation in time algorithm pairs up elements. The angle is the pair counter shifted by an amount determined by the stage. Because the algorithm is performed in place, the output is bit-reversed. We fix this on the way out by reversing the order of the address bits when reading the memory during the output state, which costs only wiring.

To keep the pin count small, all data enters and leaves the chip serially, one bit per cycle. An input shift register collects 16 bits of `data_in` into a word, which is then written to memory by the controller, and an output shift register loads a word from memory and shifts it out on `data_out`. The system is driven by two handshake signals: `begin_input` starts a transfer after `input_ready` is high, and `begin_output` starts reading results back after `output_ready` goes high at the end of the transform. The top level `fft_top` module wraps the core with input and output pads for the eight external signals.

= Simulated Results

@rtl_waveform shows the RTL ModelSim simulation waveform for the FFT implementation. Because we have a block size of 512, the simulation is not very visible from a birds' eye view.

#figure(
  image("rtl_waveform.png"),
  caption: "RTL simulation waveform for the FFT implementation",
  placement: top,
  scope: "parent",
) <rtl_waveform>

@netlist_waveform shows the gate-level netlist ModelSim simulation waveform for the FFT implementation. While the zoom also does obscure quite a bit, you can tell it shows the same waveform as the RTL simulation, which means that the synthesis process did not introduce any functional errors. We additionally ran the netlist against the same Python implementation of the FFT that we used to verify the RTL simulation, and it produced the same output, which further confirms that the synthesis process did not introduce any functional errors.

#figure(
  image("netlist_waveform.png"),
  caption: "Gate-level netlist simulation waveform for the FFT implementation",
  placement: top,
  scope: "parent",
) <netlist_waveform>

The simulated area used approximately $1.3 "mm"^2$. The design runs at 50 MHz and consumes 13 mW of power.

@final_area_rpt is the table reported in `final_area.rpt` by Genus. Units are in $mu m^2$, which translates to roughly $1.3 "mm"^2$ of area.

#figure(
  table(
    align: center,
    columns: 6,
    [*Instance*], [*Module*], [*Cell Count*], [*Cell Area*], [*Net Area*], [*Total Area*],
    `fft_top`, [], $36416$, $977723.738$, $335095.595$, $1312819.334$,
    `fft_core`, `fft`, $36408$, $873179.738$, $335005.568$, $1208185.306$,
  ),
  caption: "Genus area report for the FFT implementation",
  placement: top,
  scope: "parent",
) <final_area_rpt>

@area_final_rpt is the table reported in `area_final.rpt` by Innovus. Units are in $mu m^2$, which translates to roughly $1.3 "mm"^2$ of area. I'm unsure why the area went down slightly from synthesis to place and route -- that seems unintuitive to me.

#figure(
  table(
    align: center,
    columns: 4,
    [*Hinst Name*], [*Module Name*], [*Inst Count*], [*Total Area*],
    `fft_top`, [], $40357$, $1293834.643$,
    `fft_core`, `fft`, $40339$, $866392.755$,
  ),
  caption: "Innovus area report for the FFT implementation",
  placement: top,
  scope: "parent",
) <area_final_rpt>

@fft_top_power_rpt is a truncated version of the table reported in `fft_top_power.rpt`. Units are in Watts, which translates to roughly 13 mW of power.


#figure(
  table(
    align: center,
    columns: 5,
    [], [*Leakage (W)*], [*Internal (W)*], [*Switching (W)*], [*Total (W)*],
    [*Subtotal*], [2.28020e-06], [9.15694e-03], [3.84565e-03], [1.30049e-02],
    [*Percentage*], $0.02%$, $70.41%$, $29.57%$, $100.00%$,
  ),
  caption: "Genus power report for the FFT implementation",
  placement: top,
  scope: "parent",
) <fft_top_power_rpt>

Our `genus/SDC/fft_top.sdc` file only sets a singular constraint, seen as follows:

#figure(
  ```
  create_clock -name clk -period 20 [get_ports clk]
  ```,
  caption: "SDC file for the FFT implementation",
) <sdc_file>

Since units are in nanoseconds, this sets a clock period of 20 ns, which translates to a clock frequency of 50 MHz.

@full_chip_layout shows the entire layout of the full-chip design. However, the pads are somewhat obscured by the zoom factor, so @full_chip_layout_zoom shows a zoomed in version of the layout that makes the pads more visible.

#figure(
  image("full_chip_layout.png"),
  caption: "Layout of the full-chip design",
  placement: top,
  scope: "parent",
) <full_chip_layout>

#figure(
  image("full_chip_layout_zoom.png"),
  caption: "Zoomed in layout of the full-chip design",
  placement: top,
  scope: "parent",
) <full_chip_layout_zoom>

@timing_report shows an abridged summary of the slack in `final.rpt` reported by Genus. The slack is never negative, which means that the design meets the timing requirements set by the SDC file. Additionally, while it is much too large to fit in the report, `final_time.rpt` shows that every path is met.

#figure(
  table(
    columns: 5,
    [*Metric*], [*generic*], [*map*], [*syn_opt*], [*final*],
    [Slack (ps):], $5,504$, $4,666$, $4,665$, $4,665$,
  ),
) <timing_report>

@timing_final_rpt shows the first few lines of the `timing_final.rpt` file reported by Innovus. The singular path that it reports is met and all necessary times are positive, which means that the design meets the timing requirements.

#figure(
  ```
  Path 1: MET Setup Check with Pin fft_core/memory_reg[240][15]/CLK 
  Endpoint:   fft_core/memory_reg[240][15]/D          (^) checked with  leading 
  edge of 'clk'
  Beginpoint: fft_core/control_stage_counter_reg[1]/Q (^) triggered by  leading 
  edge of 'clk'
  Path Groups: {clk}
  Analysis View: wc
  Other End Arrival Time          2.612
  - Setup                         0.235
  + Phase Shift                  20.000
  + CPPR Adjustment               0.000
  = Required Time                22.378
  - Arrival Time                 19.192
  = Slack Time                    3.186
  ```,
  caption: "Timing report for the FFT implementation",
  placement: top,
  scope: "parent",
) <timing_final_rpt>

= Physical Verification

@netlist_drc is a screenshot of the DRC report generated by `virtuoso` after running the `pads_runset` DRC check.

#figure(
  image("p_and_r_drc.png"),
  caption: "DRC report for the gate-level netlist",
  placement: top,
  scope: "parent",
) <netlist_drc>

@netlist_lvs is a screenshot of the LVS report generated by `virtuoso`. It compares the LVS generated SPICE file against the netlist generated by `genus`.

#figure(
  image("p_and_r_lvs.png"),
  caption: "LVS report for the gate-level netlist",
  placement: top,
  scope: "parent",
) <netlist_lvs>

@full_chip_drc is a screenshot of the DRC report generated by `virtuoso` after running the full-chip DRC check. The report shows that there are no DRC violations, which means that the design meets the design rules set by the fabrication process.

#figure(
  image("full_chip_drc.png"),
  caption: "DRC report for the full-chip design",
  placement: top,
  scope: "parent",
) <full_chip_drc>

@full_chip_lvs is a screenshot of the LVS report generated by `virtuoso` after running the full-chip LVS check. It checks the design against the generated SPICE file and shows that there are no LVS violations, which means that the design matches the intended functionality.

#figure(
  image("full_chip_lvs.png"),
  caption: "LVS report for the full-chip design",
  placement: top,
  scope: "parent",
) <full_chip_lvs>

= Conclusion

Our implementation of the Cooley-Tukey FFT algorithm in hardware was successful. We could meet the area and power requirements, and the design passed all physical verification checks. The design runs at 50 MHz and consumes 13 mW of power.

We had a significant amount of leftover area, so we could theoretically add more functionality to the design if we wanted to. Potential future work could include implementing a larger block size, optimizing the design for lower power consumption, or adding additional features such as support for different data formats or higher precision arithmetic.
