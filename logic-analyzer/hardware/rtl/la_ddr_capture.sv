// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
module la_ddr_capture (
    input logic clk, resetn,
    input logic [2:0] command_bits, // ARM, CANCEL, EMIT (rising edges)
    input logic [15:0] sample_divider, capture_length, pretrigger_count,
    input logic [31:0] channel_mask, trigger_mask, trigger_value, sample_inputs,
    output wire [31:0] status,
    output wire [63:0] m_axis_tdata,
    output wire [7:0] m_axis_tkeep,
    output wire m_axis_tvalid, m_axis_tlast,
    input logic m_axis_tready
);
    localparam integer DEPTH = 1024;
    typedef enum logic [2:0] {IDLE, MAP_LANES, START, ACQUIRE, SEALED, EMIT} phase_t;
    phase_t phase;
    logic [2:0] previous;
    wire [2:0] cmd = command_bits & ~previous;
    wire cancel_allowed = phase != IDLE && phase != EMIT;
    logic drained, cancelled, config_error;
    logic [15:0] divider_q, length_q, pretrigger_q;
    logic [31:0] trigger_mask_q, trigger_value_q, remaining_mask;
    logic [4:0] scan_index;
    logic [5:0] selected;
    logic [4:0] lane_index [0:31];
    logic [31:0] occupied;
    wire [1:0] width_mode = selected <= 8 ? 2'd0 : selected <= 16 ? 2'd1 : 2'd2;
    wire [31:0] raw, dense;
    wire raw_valid, raw_last, pack_ready;
    wire [15:0] unused_count;
    wire unused_core_busy, unused_core_done, unused_core_error;

    assign status = {16'h5344, 9'b0, width_mode, config_error, cancelled, drained,
                     phase == SEALED, phase != IDLE};

    for (genvar lane = 0; lane < 32; lane++) begin : compact
        assign dense[lane] = occupied[lane] ? raw[lane_index[lane]] : 1'b0;
    end

    // Store original lane numbers; the trigger sees the original lane space.
    // Only this DMA variant resets the capture core upon returning to IDLE.
    // The packer is NOT reset on cancel. Before EMIT it has accepted no data.
    capture_core #(.DEPTH(DEPTH)) sampler (
        .clk(clk), .resetn(resetn && phase != IDLE), .arm(phase == START),
        .sample_divider(divider_q), .channel_mask(32'hffffffff),
        .trigger_mask(trigger_mask_q), .trigger_value(trigger_value_q),
        .capture_length(length_q), .pretrigger_count(pretrigger_q), .sample_inputs(sample_inputs),
        .busy(unused_core_busy), .done(unused_core_done), .config_error(unused_core_error),
        .captured_count(unused_count), .m_axis_tdata(raw), .m_axis_tvalid(raw_valid),
        .m_axis_tready(phase == EMIT && pack_ready), .m_axis_tlast(raw_last)
    );
    la_record_pack packer (
        .clk(clk), .resetn(resetn), .s_data(dense), .s_width(width_mode),
        .s_valid(raw_valid && phase == EMIT), .s_last(raw_last), .s_ready(pack_ready),
        .m_data(m_axis_tdata), .m_keep(m_axis_tkeep), .m_valid(m_axis_tvalid),
        .m_last(m_axis_tlast), .m_ready(m_axis_tready)
    );

    always_ff @(posedge clk) begin
        if (!resetn) begin
            phase <= IDLE;
            previous <= '0;
            drained <= 0;
            cancelled <= 0;
            config_error <= 0;
            divider_q <= '0;
            length_q <= '0;
            pretrigger_q <= '0;
            trigger_mask_q <= '0;
            trigger_value_q <= '0;
            remaining_mask <= '0;
            selected <= '0;
            scan_index <= '0;
            occupied <= '0;
        end else begin
            previous <= command_bits;
            if (cancel_allowed && cmd[1]) begin
                cancelled <= 1;
                phase <= IDLE;
            end else case (phase)
                IDLE: if (cmd[0] && !cmd[1]) begin
                    drained <= 0;
                    cancelled <= 0;
                    selected <= 0;
                    occupied <= 0;
                    scan_index <= 0;
                    config_error <= capture_length == 0 || capture_length > DEPTH ||
                                    pretrigger_count >= capture_length || channel_mask == 0;
                    if (capture_length != 0 && capture_length <= DEPTH &&
                        pretrigger_count < capture_length && channel_mask != 0) begin
                        divider_q <= sample_divider;
                        length_q <= capture_length;
                        pretrigger_q <= pretrigger_count;
                        trigger_mask_q <= trigger_mask;
                        trigger_value_q <= trigger_value;
                        remaining_mask <= channel_mask;
                        phase <= MAP_LANES;
                    end
                end
                // One lane per cycle prepares the mux selectors, off the sample
                // path. Once armed the mapping cannot change until the final beat.
                MAP_LANES: begin
                    if (remaining_mask[0]) begin
                        lane_index[selected[4:0]] <= scan_index;
                        occupied[selected[4:0]] <= 1'b1;
                        selected <= selected + 1'b1;
                    end
                    remaining_mask <= remaining_mask >> 1;
                    scan_index <= scan_index + 1'b1;
                    if (scan_index == 31) phase <= START;
                end
                START: phase <= ACQUIRE;
                ACQUIRE: if (raw_valid) phase <= SEALED;
                SEALED: if (cmd[2]) phase <= EMIT;
                EMIT: if (m_axis_tvalid && m_axis_tready && m_axis_tlast) begin
                    drained <= 1;
                    phase <= IDLE;
                end
                default: phase <= IDLE;
            endcase
        end
    end
endmodule
