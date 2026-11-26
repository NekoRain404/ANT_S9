// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// Control-domain wrapper for a sealed-frame external sampler. Status is
// intentionally not the internal counter's GPIO ABI. Every status output is
// synchronous to control_clk; only command_bits rising edges are acted on.
module la_external_capture #(
    parameter integer MAILBOX_TIMEOUT = 1024
) (
    input  logic        control_clk, sample_clk, resetn,
    input  logic [2:0]  command_bits, // ARM, CANCEL, EMIT, bit 0 first
    input  logic [31:0] channel_mask, trigger_mask, trigger_value,
    input  logic [15:0] capture_length, pretrigger_count,
    input  logic [31:0] early_sample, late_sample,
    output wire         busy, sealed, emitting,
    output logic        drained, cancelled, config_error, rejected,
    output wire         clock_fault,
    output logic [1:0]  profile,
    output logic [10:0] sample_count,
    output wire [63:0]  m_axis_tdata,
    output wire [7:0]   m_axis_tkeep,
    output wire         m_axis_tvalid, m_axis_tlast,
    input  logic        m_axis_tready
);
    typedef enum logic [3:0] {IDLE, MAP, ARM_SEND, ARM_WAIT, POLL_SEND, POLL_WAIT,
                              OWNED, READ_ISSUE, READ_FEED, TAIL,
                              CLEAR_SEND, CLEAR_WAIT, FAULT} phase_t;
    phase_t phase;
    localparam logic [2:0] ARM = 1, CANCEL = 2, EMIT = 4;
    logic [2:0] previous;
    wire [2:0] cmd = command_bits & ~previous;
    wire start = (phase == IDLE) && (cmd == ARM);
    wire emit = (phase == OWNED) && (cmd == EMIT);
    wire cancel = (cmd == CANCEL) && (phase == MAP || phase == ARM_SEND ||
                  phase == ARM_WAIT || phase == POLL_SEND || phase == POLL_WAIT || phase == OWNED);
    logic cancel_pending;
    wire cancel_this = cancel || cancel_pending;
    logic [127:0] config_q;
    logic [31:0] map_mask, occupied;
    logic [4:0] map_index, selected;
    logic [4:0] lanes [0:31];
    wire [31:0] rd_data, dense;
    logic [9:0] rd_addr;
    logic [10:0] remaining;
    wire pack_ready;

    wire control_resetn, sample_resetn;
    wire req_valid = ((phase == ARM_SEND || phase == POLL_SEND) && !cancel_this) || phase == CLEAR_SEND;
    wire [1:0] op = (phase == ARM_SEND) ? 2'd1 : (phase == CLEAR_SEND) ? 2'd2 : 2'd0;
    wire req_ready, resp_valid, sample_arm, sample_clear;
    wire [24:0] response;
    wire [129:0] request;
    wire sampler_error, sampler_sealed;
    wire [1:0] sampler_profile;
    wire [10:0] sampler_count;
    wire [9:0] sampler_first;
    wire unused_busy, unused_recording;

    assign busy = phase != IDLE;
    assign sealed = phase == OWNED;
    assign emitting = phase == READ_ISSUE || phase == READ_FEED || phase == TAIL;

    la_sample_mailbox #(.TIMEOUT_CYCLES(MAILBOX_TIMEOUT)) mailbox_i (
        .resetn(resetn), .control_clk(control_clk), .sample_clk(sample_clk),
        .control_resetn(control_resetn), .sample_resetn(sample_resetn),
        .req_valid(req_valid), .req_ready(req_ready), .req_payload({op, config_q}),
        .resp_valid(resp_valid), .resp_dest(response), .fault(clock_fault),
        .sample_arm(sample_arm), .sample_clear(sample_clear), .req_dest(request),
        .sample_snapshot({sampler_error, sampler_sealed, sampler_profile, sampler_count, sampler_first})
    );
    la_adaptive_sampler sampler (
        .clk(sample_clk), .resetn(sample_resetn), .arm(sample_arm), .cancel(sample_clear),
        .channel_mask(request[127:96]), .trigger_mask(request[95:64]), .trigger_value(request[63:32]),
        .capture_length(request[31:16]), .pretrigger_count(request[15:0]),
        .early_sample(early_sample), .late_sample(late_sample),
        .busy(unused_busy), .recording(unused_recording), .sealed(sampler_sealed),
        .config_error(sampler_error), .profile(sampler_profile), .sample_count(sampler_count),
        .first_address(sampler_first), .rd_clk(control_clk), .rd_en(control_resetn && phase == READ_ISSUE),
        .rd_addr(rd_addr), .rd_data(rd_data)
    );
    for (genvar i=0; i<32; i++) begin : compact
        assign dense[i] = occupied[i] ? rd_data[lanes[i]] : 1'b0;
    end
    la_record_pack packer (
        .clk(control_clk), .resetn(control_resetn), .s_data(dense), .s_width(profile),
        .s_valid(phase == READ_FEED), .s_last(remaining == 1), .s_ready(pack_ready),
        .m_data(m_axis_tdata), .m_keep(m_axis_tkeep), .m_valid(m_axis_tvalid),
        .m_last(m_axis_tlast), .m_ready(m_axis_tready)
    );

    always_ff @(posedge control_clk) begin
        if (!control_resetn) begin
            phase <= IDLE;
            previous <= 0;
            drained <= 0;
            cancelled <= 0;
            config_error <= 0;
            rejected <= 0;
            cancel_pending <= 0;
            profile <= 0;
            sample_count <= 0;
        end else begin
            previous <= command_bits;
            if (cmd != 0 && !(start || emit || (cancel && !cancel_pending))) rejected <= 1;
            if (cancel) cancel_pending <= 1;
            if (clock_fault) phase <= FAULT;
            else case (phase)
                IDLE: if (start) begin
                    drained <= 0;
                    cancelled <= 0;
                    config_error <= 0;
                    rejected <= 0;
                    cancel_pending <= 0;
                    profile <= 0;
                    sample_count <= 0;
                    phase <= MAP;
                end
                MAP: if (cancel_this) phase <= CLEAR_SEND;
                     else if (map_index == 31) phase <= ARM_SEND;
                ARM_SEND: if (cancel_this) phase <= CLEAR_SEND;
                          else if (req_ready) phase <= ARM_WAIT;
                ARM_WAIT: if (resp_valid) begin
                    if (cancel_this) phase <= CLEAR_SEND;
                    else if (response[24]) begin
                        config_error <= 1;
                        phase <= IDLE;
                    end else phase <= POLL_SEND;
                end
                POLL_SEND: if (cancel_this) phase <= CLEAR_SEND;
                           else if (req_ready) phase <= POLL_WAIT;
                POLL_WAIT: if (resp_valid) begin
                    if (cancel_this) phase <= CLEAR_SEND;
                    else if (response[23]) begin
                        {profile, sample_count} <= response[22:10];
                        phase <= OWNED;
                    end else phase <= POLL_SEND;
                end
                OWNED: if (cancel_this) begin
                           sample_count <= 0;
                           phase <= CLEAR_SEND;
                       end else if (emit) phase <= READ_ISSUE;
                READ_ISSUE: phase <= READ_FEED;
                READ_FEED: if (pack_ready) phase <= (remaining == 1) ? TAIL : READ_ISSUE;
                TAIL: if (m_axis_tvalid && m_axis_tready && m_axis_tlast) phase <= CLEAR_SEND;
                CLEAR_SEND: if (req_ready) phase <= CLEAR_WAIT;
                CLEAR_WAIT: if (resp_valid) begin
                    drained <= !cancel_pending;
                    cancelled <= cancel_pending;
                    phase <= IDLE;
                end
                default: phase <= FAULT;
            endcase
        end
    end

    // Only active in phases reached after initialization of the associated
    // registers. Mapping is off the acquisition and AXIS handshake paths.
    always_ff @(posedge control_clk) begin
        if (control_resetn && start) begin
            config_q <= {channel_mask, trigger_mask, trigger_value, capture_length, pretrigger_count};
            map_mask <= channel_mask;
            occupied <= 0;
            map_index <= 0;
            selected <= 0;
        end else if (control_resetn && phase == MAP && !cancel_this) begin
            if (map_mask[0]) begin
                lanes[selected] <= map_index;
                occupied[selected] <= 1;
                selected <= selected + 1'b1;
            end
            map_mask <= map_mask >> 1;
            map_index <= map_index + 1'b1;
        end

        if (control_resetn && phase == POLL_WAIT && resp_valid && response[23] && !cancel_this) begin
            rd_addr <= response[9:0];
            remaining <= response[20:10];
        end else if (control_resetn && phase == READ_FEED && pack_ready) begin
            rd_addr <= rd_addr + 1'b1;
            remaining <= remaining - 1'b1;
        end
    end
endmodule
