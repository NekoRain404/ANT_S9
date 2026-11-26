`timescale 1ns/1ps
module tb_external_capture;
    logic control_clk = 0, sample_clk = 0, resetn = 0, run_sample_clk = 1;
    always #10 control_clk = ~control_clk;
    initial begin #2.137; forever begin #5.035; if (run_sample_clk) sample_clk = ~sample_clk; end end

    localparam logic [2:0] ARM = 1, CANCEL = 2, EMIT = 4;
    logic [2:0] command_bits = 0;
    logic [31:0] channel_mask = 0, trigger_mask = 0, trigger_value = 0;
    logic [15:0] capture_length = 0, pretrigger_count = 0;
    logic [31:0] early_sample = 0, late_sample = 0;
    wire busy, sealed, emitting, drained, cancelled, config_error, rejected, clock_fault;
    wire [1:0] profile;
    wire [10:0] sample_count;
    wire [63:0] m_axis_tdata;
    wire [7:0] m_axis_tkeep;
    wire m_axis_tvalid, m_axis_tlast;
    logic m_axis_tready = 0;
    la_external_capture #(.MAILBOX_TIMEOUT(48)) dut (.*);

    // The sample stimulus changes under unrelated control/sample clocks. A
    // trigger marker is only set on demand, never by the varying payload.
    logic mark_early = 0, mark_late = 0;
    int tick = 0;
    function automatic logic [31:0] raw(input int n, input logic mark);
        return {mark, 31'((n+1)*32'h679fc3d1 ^ ((n+13) << 21))};
    endfunction
    always @(negedge sample_clk) begin
        early_sample = raw(tick*2, mark_early);
        late_sample = raw(tick*2+1, mark_late);
        tick++;
    end

    // Predict expected data from input history, independently of ring BRAM or
    // first address. Match index is marked on the input, not on an RTL event.
    logic [31:0] rise_hist[int], fall_hist[int];
    always @(posedge sample_clk) begin
        rise_hist[tick] = early_sample;
        fall_hist[tick] = late_sample;
    end
    function automatic logic [31:0] dense(input logic [31:0] x, mask);
        logic [31:0] out = 0;
        int b = 0;
        for (int i=0; i<32; i++) if (mask[i]) begin out[b] = x[i]; b++; end
        return out;
    endfunction

    task automatic cmd(input logic [2:0] val);
        @(negedge control_clk); command_bits = val;
        @(negedge control_clk); command_bits = 0;
    endtask
    task automatic reset_all;
        @(negedge control_clk);
        #1 resetn = 0; command_bits = 0; m_axis_tready = 0;
        repeat (6) @(negedge control_clk);
        resetn = 1;
        repeat (8) @(negedge control_clk);
        if (busy || sealed || emitting || drained || cancelled || config_error || rejected || clock_fault || m_axis_tvalid)
            $fatal(1,"status not clear after reset");
    endtask
    task automatic config_set(input logic [31:0] mask, input int count, pre_count);
        @(negedge control_clk);
        channel_mask = mask; capture_length = 16'(count); pretrigger_count = 16'(pre_count);
        trigger_mask = 32'h80000000; trigger_value = trigger_mask;
    endtask
    task automatic frame(input logic [31:0] mask, input int count, pre_count,
                         input int expected_profile, input logic on_late,
                         input int delay_ticks, input bit reject_during_emit);
        int origin, p, block_bytes, frame_bytes, byte_index, n, k, e;
        logic [31:0] word_value, in_value;
        logic [63:0] expected_data;
        logic [7:0] expected_keep;
        bit take;
        config_set(mask, count, pre_count);
        // EMIT while idle must be rejected without creating a phantom frame.
        cmd(EMIT);
        if (!rejected || busy || m_axis_tvalid) $fatal(1,"idle emit not rejected");
        cmd(ARM);
        // Live GP0 fields must no longer matter, even while the map is built.
        channel_mask = 0; trigger_mask = 0; trigger_value = 0;
        capture_length = 0; pretrigger_count = 0;
        repeat (delay_ticks) @(posedge sample_clk);
        #1;
        // Keep early trigger high for two rising edges in /2 mode, then
        // infer which phase from the independently predicted stream below.
        mark_early = !on_late; mark_late = on_late;
        @(posedge sample_clk); origin = tick;
        if (expected_profile == 2) begin
            @(posedge sample_clk);
            if (tick != origin+1) $fatal(1,"trigger stimulus did not wait one sample clock");
        end
        #1; mark_early = 0; mark_late = 0;
        $display("Expect profile %0d, %0d samples, trigger at input tick %0d", expected_profile, count, origin);
        wait (sealed);
        if (clock_fault || rejected || config_error || sample_count != count || profile != expected_profile)
            $fatal(1,"bad sealed descriptor profile=%0d count=%0d", profile, sample_count);
        if (m_axis_tvalid) $fatal(1,"DMA output before EMIT");
        cmd(EMIT);
        if (reject_during_emit) begin
            wait (m_axis_tvalid);
            cmd(CANCEL); cmd(ARM); cmd(EMIT);
            if (!rejected || !busy || !emitting || drained || cancelled || !m_axis_tvalid)
                $fatal(1,"command damaged stalled emission");
        end
        frame_bytes = count * (1 << expected_profile);
        byte_index = 0;
        // With /2 there are two legal clock phases. The first beat must match
        // one entire history; all remaining bytes must match that same phase.
        p = -1;
        while (byte_index < frame_bytes) begin
            @(negedge control_clk); m_axis_tready = $urandom_range(0, 3) == 0;
            @(posedge control_clk);
            if (m_axis_tvalid && m_axis_tready) begin
                block_bytes = (frame_bytes-byte_index >= 8) ? 8 : frame_bytes-byte_index;
                expected_keep = 8'((1 << block_bytes)-1);
                if (m_axis_tkeep !== expected_keep || m_axis_tlast !== (byte_index+block_bytes == frame_bytes))
                    $fatal(1,"bad framing byte %0d keep=%h last=%b", byte_index, m_axis_tkeep, m_axis_tlast);
                take = 0;
                for (int candidate=0; candidate<(expected_profile == 2 ? 2 : 1); candidate++) begin
                    expected_data = 0;
                    for (int b=0; b<block_bytes; b++) begin
                        k = byte_index+b;
                        n = (k >>> expected_profile)-pre_count;
                        if (expected_profile == 0) begin
                            e = origin*2+n+int'(on_late);
                            in_value = (e%2 != 0) ? fall_hist[e/2] : rise_hist[e/2];
                        end else in_value = rise_hist[origin+candidate+n*(1 << (expected_profile-1))];
                        word_value = dense(in_value, mask);
                        expected_data[b*8+:8] = 8'(word_value >> (8*(k % (1 << expected_profile))));
                    end
                    if ((p == -1 || p == candidate) && m_axis_tdata === expected_data) begin
                        take = 1; p = candidate;
                    end
                end
                if (!take) $fatal(1,"byte stream mismatch: profile=%0d index=%0d got=%h expected=%h", expected_profile, byte_index, m_axis_tdata, expected_data);
                byte_index += block_bytes;
            end
        end
        @(negedge control_clk); m_axis_tready = 0;
        if (!busy || drained) $fatal(1,"ownership released before CLEAR acknowledgment");
        wait (drained);
        if (busy || clock_fault || m_axis_tvalid) $fatal(1,"did not return to idle after drain");
        $display("Verified %0d chronological bytes, profile %0d", frame_bytes, expected_profile);
    endtask

    logic held = 0;
    logic [72:0] held_word;
    always @(posedge control_clk) begin
        if (resetn && held && (!m_axis_tvalid || held_word !== {m_axis_tlast,m_axis_tkeep,m_axis_tdata}))
            $fatal(1,"AXIS changed under backpressure");
        held <= resetn && m_axis_tvalid && !m_axis_tready;
        held_word <= {m_axis_tlast,m_axis_tkeep,m_axis_tdata};
    end

    task automatic bram_reset_edge_check(input bit reading);
        if (reading) wait (dut.sampler.rd_en === 1'b1);
        else wait (dut.sampler.write_even === 1'b1 && dut.sampler.write_odd === 1'b1);
        // Invoke after a rising edge in an active port cycle. The enables
        // must remain stable through this sub-cycle reset assertion; routing
        // asynchronous assertions to a BRAM CE can corrupt the RAM contents.
        #1 resetn = 0;
        #1;
        if (reading ? dut.sampler.rd_en !== 1'b1 :
                      {dut.sampler.write_even, dut.sampler.write_odd} !== 2'b11)
            $fatal(1,"BRAM port enable changed asynchronously on reset (read=%0d)", reading);
        reset_all();
        $display("Verified synchronous BRAM port-enable transition on reset (read=%0d)", reading);
    endtask

    task automatic stopped_clock_reset_epoch;
        bit found = 0;
        // Choose the reset precondition without assuming a fixed relative
        // clock phase: an unread frame whose sealing POLL left ACK high.
        for (int attempt=0; attempt<12 && !found; attempt++) begin
            config_set(32'h80000003, 1, 0); cmd(ARM);
            wait (dut.sampler.recording);
            repeat (attempt) @(negedge control_clk);
            mark_early = 1; wait (sealed); mark_early = 0;
            found = dut.mailbox_i.ack_toggle === 1'b1;
            if (!found) begin cmd(CANCEL); wait (cancelled); end
        end
        if (!found) $fatal(1,"failed to set up a sealed frame with ACK high");
        // Park after driving both sample markers low. Reset and re-arm with
        // the clock still stopped, same size/profile, different channel map.
        @(negedge sample_clk); #1; run_sample_clk = 0;
        reset_all();
        config_set(32'h80000025, 1, 0); cmd(ARM);
        wait (dut.phase == dut.ARM_WAIT);
        repeat (10) @(negedge control_clk);
        run_sample_clk = 1;
        repeat (32) begin
            @(negedge control_clk);
            if (sealed || m_axis_tvalid || clock_fault)
                $fatal(1,"stopped-clock reset published a pre-reset capture or faulted");
        end
        if (!dut.sampler.recording) $fatal(1,"fresh ARM lost after stopped-clock reset");
        mark_early = 1; wait (sealed); mark_early = 0;
        cmd(CANCEL); wait (cancelled);
        $display("Verified reset and re-arm during stopped sample clock with stale ACK high");
    endtask

    initial begin
        reset_all();
        config_set(32'h80000003, 7, 1);
        cmd(ARM | EMIT);
        if (!rejected || busy) $fatal(1,"multi-command edge not rejected atomically");
        config_set(32'h1, 7, 1); cmd(ARM);
        wait (config_error);
        if (busy || sealed || m_axis_tvalid) $fatal(1,"invalid config created a frame");
        config_set(32'h80000003, 5, 1); cmd(ARM); cmd(CANCEL);
        wait (cancelled);
        if (busy || sealed || m_axis_tvalid) $fatal(1,"mapping cancel leaked frame");
        config_set(32'h80000003, 5, 1); cmd(ARM);
        wait (dut.phase == dut.POLL_WAIT && dut.sampler.recording);
        cmd(CANCEL); wait (cancelled);
        if (busy || sealed || clock_fault) $fatal(1,"in-flight poll cancel failed");
        frame(32'h81010159, 1024, 817, 0, 1, 1300, 1);
        frame(32'ha2122625, 9, 3, 1, 0, 180, 0);
        frame(32'hffbffffd, 19, 4, 2, 0, 180, 0);

        // Cancel an unread sealed frame. The next arm may execute only after
        // the sample-domain clear, even if the trigger raced the command.
        config_set(32'h80000003, 1, 0); cmd(ARM);
        mark_early = 1; wait (sealed); mark_early = 0;
        cmd(CANCEL); wait (cancelled);
        if (busy || sealed || m_axis_tvalid) $fatal(1,"sealed cancel leaked frame");
        frame(32'h80000025, 1, 0, 0, 0, 180, 0);

        config_set(32'h80000003, 3, 0); cmd(ARM);
        repeat (120) @(negedge control_clk); run_sample_clk = 0;
        repeat (60) @(negedge control_clk);
        if (!busy || !clock_fault || sealed || m_axis_tvalid) $fatal(1,"missing clock did not fail closed");
        run_sample_clk = 1;
        repeat (100) @(negedge control_clk);
        cmd(ARM);
        if (!clock_fault || sealed || m_axis_tvalid) $fatal(1,"late reply cleared fault");
        reset_all();
        frame(32'h80000025, 5, 1, 0, 0, 180, 0);

        // With a sealed frame the BRAM reader still runs after clock loss.
        // It must neither release nor time out a stalled final beat. After
        // the handshake CLEAR itself cannot be acknowledged, so it faults.
        config_set(32'h80000003, 3, 0); cmd(ARM);
        mark_early = 1; wait (sealed); mark_early = 0;
        @(negedge control_clk); run_sample_clk = 0;
        cmd(EMIT); wait (m_axis_tvalid);
        repeat (70) @(negedge control_clk);
        if (clock_fault || !emitting || drained || !m_axis_tvalid || !m_axis_tlast || m_axis_tkeep != 8'h07)
            $fatal(1,"stalled last beat was released or lost after clock stop");
        m_axis_tready = 1;
        @(negedge control_clk); m_axis_tready = 0;
        repeat (60) @(negedge control_clk);
        if (!clock_fault || !busy || drained || m_axis_tvalid) $fatal(1,"CLEAR timeout incorrectly retired ownership");
        reset_all(); run_sample_clk = 1;

        // A reset of both controller and producer must flush a pending beat.
        config_set(32'h80000003, 17, 0); cmd(ARM);
        mark_early = 1; wait (sealed); mark_early = 0;
        cmd(EMIT); wait (m_axis_tvalid);
        run_sample_clk = 0; reset_all(); run_sample_clk = 1;
        frame(32'h80000025, 11, 1, 0, 1, 180, 0);
        config_set(32'h80000003, 7, 1); cmd(ARM);
        bram_reset_edge_check(0);
        config_set(32'h80000003, 7, 1); cmd(ARM);
        wait (dut.sampler.recording);
        repeat (6) @(negedge sample_clk);
        mark_early = 1; wait (sealed); mark_early = 0;
        fork
            cmd(EMIT);
            bram_reset_edge_check(1);
        join
        stopped_clock_reset_epoch();
        $display("PASS: external capture immutable config, async mailbox, cancel, reset, clock loss and complete AXIS byte stream");
        $finish;
    end
    initial begin
        #2_000_000;
        $fatal(1,"external capture timeout: phase=%0d sampler=%0d mailbox=%0d fault=%b status=%b%b%b%b%b%b metadata=%0d/%0d",
               dut.phase, dut.sampler.state, dut.mailbox_i.sample_state, clock_fault,
               busy, sealed, emitting, cancelled, drained, config_error, profile, sample_count);
    end
endmodule
