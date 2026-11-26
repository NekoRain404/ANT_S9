`timescale 1ns/1ps
// Sample-domain core. The IDDR provides an aligned early/late pair on every
// 100 MHz clock. arm/cancel and configuration are synchronous to clk; neither
// command is an AXI-domain pulse. A sealed record may be read in rd_clk only
// after the caller has safely transferred its metadata/ownership. Cancel
// doubles as release; the caller must stop all reads before releasing a record.
module la_adaptive_sampler (
    input  logic        clk, resetn, arm, cancel,
    input  logic [31:0] channel_mask, trigger_mask, trigger_value,
    input  logic [15:0] capture_length, pretrigger_count,
    input  logic [31:0] early_sample, late_sample,
    output wire         busy, recording, sealed,
    output logic        config_error,
    output logic [1:0]  profile, // 0: 5 ns; 1: 10 ns; 2: 20 ns at 100 MHz
    output logic [9:0]  first_address,
    output logic [10:0] sample_count,
    input  logic        rd_clk, rd_en,
    input  logic [9:0]  rd_addr,
    output wire [31:0]  rd_data
);
    typedef enum logic [1:0] {IDLE, SELECT_PROFILE, RECORD, SEALED} state_t;
    state_t state;
    logic [31:0] channels_q, mask_q, value_q, scan_mask;
    logic [4:0] scan_index;
    logic [5:0] enabled_count;
    wire [5:0] count_next = enabled_count + 6'(scan_mask[0]);
    logic [9:0] write_ptr, first_base, pre_left;
    logic [10:0] post_inclusive, post_left;
    logic triggered, skip_cycle;

    logic group_valid, match_a, match_b;
    logic [31:0] data_a, data_b;
    wire pair_mode = (profile == 0);
    wire take_group = recording && ((profile != 2) || !skip_cycle);
    wire process_group = resetn && recording && group_valid && !cancel;
    wire hit_a = (pre_left == 0) && match_a;
    wire hit_b = pair_mode && (pre_left <= 1) && match_b;
    wire hit = hit_a || hit_b;
    wire hits_late = !hit_a && hit_b;
    // Once triggered there is at most one odd-sized tail. If the trigger
    // itself is that tail, don't write an extra sample over the oldest entry
    // of a full-depth frame. Before the trigger the pointer may wrap freely.
    wire take_b = pair_mode && (triggered ? (post_left > 1) :
                               (!hit_a || post_inclusive > 1));
    wire [1:0] advance = take_b ? 2'd2 : 2'd1;
    // Two-sample writes are always aligned to even addresses: such groups
    // begin at zero and advance by two except at the final sample of a frame.
    wire write_even = process_group && !write_ptr[0];
    wire write_odd = process_group && (write_ptr[0] || take_b);
    wire [31:0] odd_input = pair_mode ? data_b : data_a;

    (* ram_style = "block" *) logic [31:0] mem_even [0:511];
    (* ram_style = "block" *) logic [31:0] mem_odd [0:511];
    logic [31:0] even_read, odd_read;
    logic read_odd;

    assign busy = (state != IDLE);
    assign recording = (state == RECORD);
    assign sealed = (state == SEALED);
    assign rd_data = read_odd ? odd_read : even_read;

    // No reset on the RAM or read data. Reading before ownership transfer is
    // outside the interface contract. No mixed-clock read/write collision is
    // needed during a valid transaction.
    always_ff @(posedge clk) begin
        if (write_even) mem_even[write_ptr[9:1]] <= data_a;
        if (write_odd) mem_odd[write_ptr[9:1]] <= odd_input;
    end
    always_ff @(posedge rd_clk) begin
        if (rd_en) read_odd <= rd_addr[0];
        if (rd_en && !rd_addr[0]) even_read <= mem_even[rd_addr[9:1]];
        if (rd_en && rd_addr[0]) odd_read <= mem_odd[rd_addr[9:1]];
    end

    // Pipeline the input compare so original-lane equality doesn't feed the
    // trigger/write controller on the same edge as the IDDR outputs change.
    always_ff @(posedge clk) begin
        if (!resetn || cancel) group_valid <= 1'b0;
        else group_valid <= take_group;
        if (take_group) begin
            data_a <= early_sample & channels_q;
            data_b <= late_sample & channels_q;
            match_a <= ((early_sample & mask_q) == value_q);
            match_b <= ((late_sample & mask_q) == value_q);
        end
    end

    always_ff @(posedge clk) begin
        if (!resetn) begin
            state <= IDLE;
            profile <= 0;
            config_error <= 0;
            first_address <= 0;
            sample_count <= 0;
        end else if (cancel) begin
            state <= IDLE;
            config_error <= 0;
            sample_count <= 0;
        end else case (state)
            IDLE: if (arm) begin
                sample_count <= 0;
                config_error <= (capture_length == 0 || capture_length > 1024 ||
                                 pretrigger_count >= capture_length || channel_mask == 0 ||
                                 (trigger_mask & ~channel_mask) != 0 || (trigger_value & ~trigger_mask) != 0);
                if (capture_length != 0 && capture_length <= 1024 &&
                    pretrigger_count < capture_length && channel_mask != 0 &&
                    (trigger_mask & ~channel_mask) == 0 && (trigger_value & ~trigger_mask) == 0) begin
                    channels_q <= channel_mask;
                    mask_q <= trigger_mask;
                    value_q <= trigger_value;
                    sample_count <= capture_length[10:0];
                    pre_left <= pretrigger_count[9:0];
                    post_inclusive <= capture_length[10:0] - pretrigger_count[10:0];
                    write_ptr <= 0;
                    first_base <= 10'd0 - pretrigger_count[9:0];
                    scan_mask <= channel_mask;
                    scan_index <= 0;
                    enabled_count <= 0;
                    triggered <= 0;
                    skip_cycle <= 0;
                    state <= SELECT_PROFILE;
                end
            end
            SELECT_PROFILE: begin
                enabled_count <= count_next;
                scan_mask <= scan_mask >> 1;
                scan_index <= scan_index + 1'b1;
                if (scan_index == 31) begin
                    profile <= (count_next <= 8) ? 2'd0 : (count_next <= 16) ? 2'd1 : 2'd2;
                    state <= RECORD;
                end
            end
            RECORD: begin
                skip_cycle <= !skip_cycle;
                if (process_group) begin
                    write_ptr <= write_ptr + 10'(advance);
                    if (!triggered) begin
                        first_base <= first_base + 10'(advance);
                        if (pre_left >= 10'(advance)) pre_left <= pre_left - 10'(advance);
                        else pre_left <= 0;
                        if (hit) begin
                            // Keep the first eligible match, even if both edges match.
                            first_address <= hits_late ? first_base + 1'b1 : first_base;
                            triggered <= 1;
                            if (post_inclusive == 1 || (!hits_late && take_b && post_inclusive == 2))
                                state <= SEALED;
                            else post_left <= post_inclusive - ((hits_late || !take_b) ? 11'd1 : 11'd2);
                        end
                    end else if (post_left <= 11'(advance)) state <= SEALED;
                    else post_left <= post_left - 11'(advance);
                end
            end
            SEALED: ; // Ownership now belongs to the reader; held until release.
            default: state <= IDLE;
        endcase
    end
endmodule
