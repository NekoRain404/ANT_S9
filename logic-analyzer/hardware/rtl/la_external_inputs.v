// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// 32 input-only lanes. Pad assignments/voltages are a separate, board-
// specific constraint set; do not use this as a raw differential receiver.
module la_external_inputs (
    input wire osc,
    input wire [31:0] pins,
    output wire sample_clk,
    output wire [31:0] early_sample, late_sample
);
    wire osc_buffered;
    IBUF osc_input (.I(osc), .O(osc_buffered));
    BUFG global_clock (.I(osc_buffered), .O(sample_clk));
    for (genvar i = 0; i < 32; i = i+1) begin : lane
        wire pin_buffered;
        IBUF data_input (.I(pins[i]), .O(pin_buffered));
        IDDR #(.DDR_CLK_EDGE("SAME_EDGE_PIPELINED")) sample_ff (
            .D(pin_buffered), .Q1(early_sample[i]), .Q2(late_sample[i]),
            .C(sample_clk), .CE(1'b1), .R(1'b0), .S(1'b0)
        );
    end
endmodule
