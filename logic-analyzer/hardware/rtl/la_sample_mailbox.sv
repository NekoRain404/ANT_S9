// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// Coherent request/reply mailbox. Only req_toggle/ack_toggle enter control
// synchronizers. The held bundles require the companion XDC in both directions.
// Preserve the registered CDC boundary in the BD's OOC synthesis.
(* KEEP_HIERARCHY = "yes" *)
module la_sample_mailbox #(
    parameter integer TIMEOUT_CYCLES = 1024 // >= 2, choose for both clock periods
) (
    input  logic         resetn, control_clk, sample_clk,
    output logic         control_resetn, sample_resetn,
    input  logic         req_valid,
    output wire          req_ready,
    input  logic [129:0] req_payload,
    output logic         resp_valid, fault,
    output logic [24:0]  resp_dest,
    output wire          sample_arm, sample_clear,
    output logic [129:0] req_dest,
    input  logic [24:0]  sample_snapshot
);
    localparam integer TIMER_BITS = $clog2(TIMEOUT_CYCLES);
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) logic [1:0] control_reset_sync, sample_reset_sync;
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) logic [1:0] req_sync, ack_sync;
    logic req_toggle, ack_toggle;
    (* KEEP = "TRUE" *) logic [129:0] req_source;
    (* KEEP = "TRUE" *) logic [24:0] resp_source;
    logic [TIMER_BITS-1:0] elapsed;
    logic pending;
    typedef enum logic [1:0] {S_IDLE, S_APPLY, S_SNAPSHOT} sample_state_t;
    sample_state_t sample_state;

    // Only the epoch tokens need asynchronous assertion. The local data
    // paths (including the BRAM clock enables) must change on local edges.
    always_ff @(posedge control_clk) control_resetn <= control_reset_sync[1];
    always_ff @(posedge sample_clk) sample_resetn <= sample_reset_sync[1];
    assign req_ready = control_resetn && !pending && !fault;
    assign sample_arm = sample_resetn && sample_state == S_APPLY && req_dest[129:128] == 2'd1;
    assign sample_clear = sample_resetn && sample_state == S_APPLY && req_dest[129:128] == 2'd2;

    // Common reset may be asserted while the oscillator is absent. In that
    // case its reset stays asserted until two live sample clocks after release.
    always_ff @(posedge control_clk or negedge resetn)
        if (!resetn) control_reset_sync <= 0;
        else control_reset_sync <= {control_reset_sync[0],1'b1};
    always_ff @(posedge sample_clk or negedge resetn)
        if (!resetn) sample_reset_sync <= 0;
        else sample_reset_sync <= {sample_reset_sync[0],1'b1};

    // The outgoing tokens, unlike their payloads, must clear even if their
    // clock is stopped. Otherwise the peer can match a pre-reset ACK or
    // interpret the stale request as a new command after its own reset.
    always_ff @(posedge control_clk or negedge control_reset_sync[1])
        if (!control_reset_sync[1]) req_toggle <= 0;
        else if (req_valid && req_ready) req_toggle <= !req_toggle;
    always_ff @(posedge sample_clk or negedge sample_reset_sync[1])
        if (!sample_reset_sync[1]) ack_toggle <= 0;
        else if (sample_resetn && sample_state == S_SNAPSHOT) ack_toggle <= req_sync[1];

    always_ff @(posedge control_clk) begin
        if (!control_resetn) begin
            ack_sync <= 0;
            pending <= 0;
            elapsed <= 0;
            fault <= 0;
            resp_valid <= 0;
        end else begin
            ack_sync <= {ack_sync[0],ack_toggle};
            resp_valid <= 0;
            if (req_valid && req_ready) begin
                pending <= 1;
                elapsed <= 0;
            end else if (pending && !fault) begin
                if (ack_sync[1] == req_toggle) begin
                    pending <= 0;
                    resp_valid <= 1;
                end else if (elapsed == TIMER_BITS'(TIMEOUT_CYCLES-1)) begin
                    fault <= 1;
                end else elapsed <= elapsed + 1'b1;
            end
        end
    end

    // The bundle registers need no reset. Their values are observed only in
    // response to a valid toggle transition in the current reset epoch.
    always_ff @(posedge control_clk) begin
        if (req_valid && req_ready) req_source <= req_payload;
        if (control_resetn && pending && !fault && ack_sync[1] == req_toggle)
            resp_dest <= resp_source;
    end
    always_ff @(posedge sample_clk) begin
        if (sample_resetn && sample_state == S_IDLE && req_sync[1] != ack_toggle)
            req_dest <= req_source;
        if (sample_resetn && sample_state == S_SNAPSHOT) resp_source <= sample_snapshot;
    end

    always_ff @(posedge sample_clk) begin
        if (!sample_resetn) begin
            req_sync <= 0;
            sample_state <= S_IDLE;
        end else begin
            req_sync <= {req_sync[0],req_toggle};
            case (sample_state)
                S_IDLE: if (req_sync[1] != ack_toggle) sample_state <= S_APPLY;
                S_APPLY: sample_state <= S_SNAPSHOT;
                S_SNAPSHOT: sample_state <= S_IDLE;
                default: sample_state <= S_IDLE;
            endcase
        end
    end
endmodule
