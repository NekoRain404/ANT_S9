`timescale 1ns/1ps
module tb_adaptive_sampler;
    logic clk = 0, rd_clk = 0;
    always #5 clk = !clk;
    initial begin #2; forever #10 rd_clk = !rd_clk; end
    logic resetn = 0, arm = 0, cancel = 0;
    logic [31:0] channel_mask = 0, trigger_mask = 0, trigger_value = 0;
    logic [15:0] capture_length = 0, pretrigger_count = 0;
    logic [31:0] early_sample = 0, late_sample = 0;
    wire busy, recording, sealed, config_error;
    wire [1:0] profile;
    wire [9:0] first_address;
    wire [10:0] sample_count;
    logic rd_en = 0;
    logic [9:0] rd_addr = 0;
    wire [31:0] rd_data;
    la_adaptive_sampler dut(.*);

    int tests = 0;
    logic [31:0] model_samples [0:4095];
    // Bit 31 is a programmable event marker. The remaining bits carry a
    // different reproducible value for every half-cycle, including odd edges.
    function automatic logic [31:0] physical_word(input int edge_no, input int event_a, event_b);
        logic [30:0] payload;
        payload = 31'(edge_no ^ (edge_no * 32'h34df27ac));
        return {edge_no == event_a || edge_no == event_b, payload};
    endfunction

    task automatic tick_command(input bit a, c);
        @(negedge clk); arm = a; cancel = c;
        @(negedge clk); arm = 0; cancel = 0;
    endtask

    task automatic run_frame(input logic [31:0] channels, input int step,
                             input int length, pre, event_a, event_b,
                             input bit auto_trigger, clobber_config);
        int tick, used, hit, index, want_first;
        logic [31:0] tag, word_expected;
        logic [9:0] ptr_hold;
        logic [10:0] count_hold;
        tag = auto_trigger ? 32'd0 : 32'h80000000;
        @(negedge clk);
        channel_mask = channels; trigger_mask = tag; trigger_value = tag;
        capture_length = 16'(length); pretrigger_count = 16'(pre);
        arm = 1;
        @(negedge clk); arm = 0;
        while (!recording) begin
            if (sealed || config_error || !busy) $fatal(1, "expected start after profile setup");
            @(negedge clk);
        end
        if (profile !== (step == 1 ? 2'd0 : step == 2 ? 2'd1 : 2'd2))
            $fatal(1, "profile mismatch mask=%h profile=%d", channels, profile);
        tick = 0;
        used = 0;
        hit = -1;
        while (!sealed) begin
            if (tick >= 6000) $fatal(1, "never sealed case %0d", tests);
            early_sample = physical_word(tick, event_a, event_b);
            late_sample = physical_word(tick + 1, event_a, event_b);
            if (clobber_config && tick == 0) begin
                channel_mask = ~channels; pretrigger_count = 16'hffff;
                capture_length = 0; trigger_mask = 0; trigger_value = 0;
                arm = 1; // Busy ARM must not overwrite this frame's parameters.
            end
            if (clobber_config && tick == 2) arm = 0;
            for (int offset = 0; offset < 2; offset++) begin
                if ((tick + offset) % step == 0) begin
                    model_samples[used] = physical_word(tick + offset, event_a, event_b) & channels;
                    if (hit < 0 && used >= pre && (model_samples[used] & tag) == tag)
                        hit = used;
                    used++;
                end
            end
            tick += 2;
            @(negedge clk);
        end
        if (hit < pre || used < hit - pre + length) $fatal(1, "premature seal: hit=%0d used=%0d", hit, used);
        // With one group in flight, the seal must not lag the final sample
        // long enough to have ingested another two complete groups.
        if (used - (hit - pre + length) > (step == 1 ? 3 : 1))
            $fatal(1, "late seal: hit=%0d used=%0d", hit, used);
        want_first = hit - pre;
        if (first_address !== 10'(want_first) || sample_count !== 11'(length) || !busy || recording)
            $fatal(1, "bad sealed metadata: ptr=%0d need=%0d count=%0d", first_address, want_first, sample_count);
        ptr_hold = first_address;
        count_hold = sample_count;
        for (index = 0; index < length; index++) begin
            @(negedge rd_clk);
            if (index % 7 == 2) begin
                rd_en = 0;
                rd_addr = 10'h1fa;
                word_expected = rd_data;
                @(negedge rd_clk);
                if (rd_data !== word_expected) $fatal(1, "read output changed during stall");
            end
            rd_addr = 10'(want_first + index);
            rd_en = 1;
            #11;
            if (rd_data !== model_samples[want_first + index])
                $fatal(1, "case %0d sample %0d got %h expected %h", tests, index,
                       rd_data, model_samples[want_first + index]);
        end
        @(negedge rd_clk); rd_en = 0;
        if (!sealed || first_address !== ptr_hold || sample_count !== count_hold)
            $fatal(1, "sealed metadata not held through readout");
        tick_command(0, 1);
        if (busy || sealed || recording) $fatal(1, "release did not go idle");
        tests++;
    endtask

    task automatic reject_config(input logic [31:0] channels, mask, value, input int length, pre);
        @(negedge clk);
        channel_mask = channels; trigger_mask = mask; trigger_value = value;
        capture_length = 16'(length); pretrigger_count = 16'(pre);
        tick_command(1, 0);
        if (!config_error || busy || sealed) $fatal(1, "accepted invalid config");
    endtask

    initial begin
        repeat (3) @(negedge clk); resetn = 1;
        reject_config(0, 0, 0, 1, 0);
        reject_config('1, 0, 0, 0, 0);
        reject_config('1, 0, 0, 1025, 0);
        reject_config('1, 0, 0, 1, 1);
        reject_config(1, 2, 2, 4, 0);
        reject_config('1, 1, 2, 4, 0);
        run_frame(32'h80000000, 1, 1, 0, -1, -1, 1, 0);
        run_frame(32'h8000103f, 1, 9, 3, 18, 19, 0, 1);
        run_frame(32'h8000103f, 1, 1, 0, 1, -1, 0, 0);
        run_frame(32'h8000103f, 1, 2, 1, 0, 1, 0, 0); // prefill between the two edges
        run_frame(32'h8000103f, 1, 1024, 1023, 2511, -1, 0, 0);
        run_frame(32'h8000123f, 2, 1024, 13, 3026, -1, 0, 0); // nine lanes
        run_frame(32'h80007fff, 2, 5, 4, 8, 9, 0, 0); // sixteen lanes
        run_frame(32'h8000ffff, 4, 51, 25, 500, -1, 0, 0); // seventeen lanes
        run_frame(32'hffffffff, 4, 1024, 1023, -1, -1, 1, 0);
        // Check cancellation while counting and while waiting for a trigger.
        tick_command(1, 0);
        if (!busy || recording) $fatal(1, "expected profile setup");
        tick_command(0, 1);
        if (busy) $fatal(1, "cancel during setup did not release sampler");
        @(negedge clk); trigger_mask = 32'h80000000; trigger_value = trigger_mask;
        early_sample = 0; late_sample = 0;
        tick_command(1, 0);
        wait (recording);
        repeat (15) @(negedge clk);
        tick_command(0, 1);
        if (busy || recording || sealed) $fatal(1, "cancel during prefill did not release sampler");
        run_frame(32'h80000003, 1, 3, 2, 4, 5, 0, 0);
        $display("PASS: adaptive sampler %0d frames, wrap, edge priority, 8/9/16/17 boundaries, cancel and dual-clock read", tests);
        $finish;
    end
    initial begin #1000000; $fatal(1, "watchdog"); end
endmodule
