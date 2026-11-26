// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// Internal-only fixture. No external PL pins or adapter IO.
module la_ddr_capture_bd (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME clk, ASSOCIATED_BUSIF M_AXIS, ASSOCIATED_RESET resetn" *)
    input wire clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME resetn, POLARITY ACTIVE_LOW" *)
    input wire resetn,
    input wire [2:0] command_bits,
    input wire [15:0] sample_divider,
    input wire [31:0] window_config, channel_mask, trigger_mask, trigger_value,
    output wire [31:0] status,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS TDATA" *)
    output wire [63:0] m_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS TKEEP" *)
    output wire [7:0] m_axis_tkeep,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS TVALID" *)
    output wire m_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS TLAST" *)
    output wire m_axis_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS TREADY" *)
    input wire m_axis_tready
);
    reg [31:0] counter;
    always @(posedge clk) begin
        if (!resetn) counter <= 32'd0;
        else counter <= counter + 32'd1;
    end

    la_ddr_capture impl (
        .clk(clk), .resetn(resetn), .command_bits(command_bits), .sample_divider(sample_divider),
        .capture_length(window_config[15:0]), .pretrigger_count(window_config[31:16]),
        .channel_mask(channel_mask), .trigger_mask(trigger_mask), .trigger_value(trigger_value),
        .sample_inputs(counter), .status(status),
        .m_axis_tdata(m_axis_tdata), .m_axis_tkeep(m_axis_tkeep), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );
endmodule
