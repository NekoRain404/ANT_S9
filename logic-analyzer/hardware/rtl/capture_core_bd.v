// Verilog wrapper keeps Vivado's Block Design module reference compatible while
// the implementation remains idiomatic SystemVerilog in capture_core.sv.
module capture_core_bd #(
    parameter integer DEPTH = 1024,
    parameter integer INTERNAL_TEST = 0
) (
    input wire clk,
    input wire resetn,
    input wire arm,
    input wire [15:0] sample_divider,
    input wire [31:0] channel_mask,
    input wire [31:0] trigger_mask,
    input wire [31:0] trigger_value,
    input wire [15:0] capture_length,
    input wire [15:0] pretrigger_count,
    input wire [31:0] sample_inputs,
    output wire busy,
    output wire done,
    output wire config_error,
    output wire [31:0] m_axis_tdata,
    output wire m_axis_tvalid,
    input wire m_axis_tready,
    output wire m_axis_tlast
);
    wire [31:0] source_samples;
    if (INTERNAL_TEST != 0) begin : test_source
        reg [31:0] counter;
        always @(posedge clk) begin
            if (!resetn) counter <= 32'd0;
            else counter <= counter + 32'd1;
        end
        assign source_samples = counter;
    end else begin : external_source
        assign source_samples = sample_inputs;
    end

    wire [15:0] captured_count_unused;
    capture_core #(.DEPTH(DEPTH)) core_i (
        .clk(clk), .resetn(resetn), .arm(arm),
        .sample_divider(sample_divider), .channel_mask(channel_mask),
        .trigger_mask(trigger_mask), .trigger_value(trigger_value),
        .capture_length(capture_length), .pretrigger_count(pretrigger_count),
        .sample_inputs(source_samples), .busy(busy), .done(done),
        .config_error(config_error), .captured_count(captured_count_unused),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready), .m_axis_tlast(m_axis_tlast)
    );
endmodule
