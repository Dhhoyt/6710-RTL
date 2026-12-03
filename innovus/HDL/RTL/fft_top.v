// Pad-level wrapper for the FFT core.
module fft_top (
    input  clk,
    input  rst,
    input  data_in,
    input  begin_input,
    input  begin_output,
    output data_out,
    output input_ready,
    output output_ready
);

    pad_in clk_pad         (.pad(clk),          .DataIn(clk_PAD));
    pad_in rst_pad         (.pad(rst),          .DataIn(rst_PAD));
    pad_in data_in_pad     (.pad(data_in),      .DataIn(data_in_PAD));
    pad_in begin_input_pad (.pad(begin_input),  .DataIn(begin_input_PAD));
    pad_in begin_output_pad(.pad(begin_output), .DataIn(begin_output_PAD));

    pad_out data_out_pad     (.pad(data_out),     .DataOut(data_out_PAD));
    pad_out input_ready_pad  (.pad(input_ready),  .DataOut(input_ready_PAD));
    pad_out output_ready_pad (.pad(output_ready), .DataOut(output_ready_PAD));

    fft fft_core (
        .clk(clk_PAD),
        .rst(rst_PAD),
        .data_in(data_in_PAD),
        .begin_input(begin_input_PAD),
        .begin_output(begin_output_PAD),
        .data_out(data_out_PAD),
        .input_ready(input_ready_PAD),
        .output_ready(output_ready_PAD)
    );

endmodule
