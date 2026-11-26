// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// External build only. Unique GPIO ABI prevents use by the counter driver.
module la_external_capture_bd (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME clk, ASSOCIATED_BUSIF M_AXIS, ASSOCIATED_RESET resetn" *)
    input wire clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME resetn, POLARITY ACTIVE_LOW" *)
    input wire resetn,
    input wire [2:0] command_bits,
    input wire ext_osc,
    input wire [31:0] ext_data,
    input wire [31:0] window_config, channel_mask, trigger_mask, trigger_value,
    output wire [31:0] status, metadata,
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
    wire sample_clk;
    wire [31:0] early_sample, late_sample;
    wire busy, sealed, emitting, drained, cancelled, config_error, rejected, clock_fault;
    wire [1:0] profile;
    wire [10:0] sample_count;
    assign status = {16'h5345, 8'b0, clock_fault, rejected, config_error, cancelled,
                     drained, emitting, sealed, busy};
    assign metadata = {19'b0, sample_count, profile};
    la_external_inputs ingress (
        .osc(ext_osc), .pins(ext_data), .sample_clk(sample_clk),
        .early_sample(early_sample), .late_sample(late_sample)
    );
    la_external_capture capture_engine (
        .control_clk(clk), .sample_clk(sample_clk), .resetn(resetn), .command_bits(command_bits),
        .capture_length(window_config[15:0]), .pretrigger_count(window_config[31:16]),
        .channel_mask(channel_mask), .trigger_mask(trigger_mask), .trigger_value(trigger_value),
        .early_sample(early_sample), .late_sample(late_sample), .busy(busy), .sealed(sealed), .emitting(emitting),
        .drained(drained), .cancelled(cancelled), .config_error(config_error), .rejected(rejected),
        .clock_fault(clock_fault), .profile(profile), .sample_count(sample_count),
        .m_axis_tdata(m_axis_tdata), .m_axis_tkeep(m_axis_tkeep), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tlast(m_axis_tlast), .m_axis_tready(m_axis_tready)
    );
endmodule
