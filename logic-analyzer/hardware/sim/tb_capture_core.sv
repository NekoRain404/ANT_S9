`timescale 1ns/1ps

module tb_capture_core;
    localparam integer DEPTH = 8;

    logic clk = 1'b0;
    logic resetn = 1'b0;
    logic arm = 1'b0;
    logic [15:0] sample_divider = 16'd0;
    logic [31:0] channel_mask = 32'hffff_ffff;
    logic [31:0] trigger_mask = 32'hffff_ffff;
    logic [31:0] trigger_value = 32'd0;
    logic [15:0] capture_length = 16'd0;
    logic [15:0] pretrigger_count = 16'd0;
    logic [31:0] sample_inputs = 32'd0;
    wire busy;
    wire done;
    wire config_error;
    wire [15:0] captured_count;
    wire [31:0] m_axis_tdata;
    wire m_axis_tvalid;
    logic m_axis_tready = 1'b1;
    wire m_axis_tlast;

    logic [31:0] received [0:15];
    logic received_last [0:15];
    integer received_count = 0;

    always #5 clk = ~clk;

    capture_core #(.DEPTH(DEPTH)) dut (
        .clk(clk),
        .resetn(resetn),
        .arm(arm),
        .sample_divider(sample_divider),
        .channel_mask(channel_mask),
        .trigger_mask(trigger_mask),
        .trigger_value(trigger_value),
        .capture_length(capture_length),
        .pretrigger_count(pretrigger_count),
        .sample_inputs(sample_inputs),
        .busy(busy),
        .done(done),
        .config_error(config_error),
        .captured_count(captured_count),
        .m_axis_tdata(m_axis_tdata),
        .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready),
        .m_axis_tlast(m_axis_tlast)
    );

    always @(posedge clk) begin
        if (m_axis_tvalid && m_axis_tready) begin
            received[received_count] <= m_axis_tdata;
            received_last[received_count] <= m_axis_tlast;
            received_count <= received_count + 1;
            if (m_axis_tlast !== (received_count == capture_length - 1))
                $fatal(1, "TLAST at wrong sample index %0d", received_count);
        end
    end

    task automatic reset_dut;
        begin
            @(negedge clk); resetn = 1'b0; arm = 1'b0;
            repeat (3) @(negedge clk);
            resetn = 1'b1;
            repeat (2) @(negedge clk);
            received_count = 0;
        end
    endtask

    task automatic pulse_arm;
        begin
            @(negedge clk); arm = 1'b1;
            @(negedge clk); arm = 1'b0;
        end
    endtask

    task automatic put_sample(input logic [31:0] value);
        begin
            @(negedge clk); sample_inputs = value;
        end
    endtask

    initial begin
        #10000;
        $fatal(1, "simulation watchdog expired");
    end

    initial begin
        reset_dut();
        capture_length = 16'd5;
        pretrigger_count = 16'd2;
        sample_divider = 16'd0;
        channel_mask = 32'hffff_ffff;
        trigger_mask = 32'hff;
        trigger_value = 32'h03;
        pulse_arm();
        put_sample(32'hA0);
        put_sample(32'h01);
        put_sample(32'h02);
        put_sample(32'h03);
        put_sample(32'h04);
        put_sample(32'h05);
        wait (received_count == 5);
        #1;
        if (received[0] !== 32'h01 || received[1] !== 32'h02 ||
            received[2] !== 32'h03 || received[3] !== 32'h04 ||
            received[4] !== 32'h05)
            $fatal(1, "pre/post-trigger order mismatch: %h %h %h %h %h",
                received[0], received[1], received[2], received[3], received[4]);
        if (!done || busy || config_error || captured_count != 5)
            $fatal(1, "capture completion status incorrect");

        reset_dut();
        capture_length = 16'd1;
        pretrigger_count = 16'd0;
        sample_divider = 16'd1;
        channel_mask = 32'h0000_000f;
        trigger_mask = 32'd0;
        trigger_value = 32'd0;
        pulse_arm();
        sample_inputs = 32'h0000_00A0;
        put_sample(32'h0000_00B5);
        wait (received_count == 1);
        #1;
        if (received[0] !== 32'h0000_0005)
            $fatal(1, "channel mask or divided sampling incorrect: %h", received[0]);
        if (!received_last[0])
            $fatal(1, "single-sample capture did not assert TLAST");

        reset_dut();
        capture_length = DEPTH + 1;
        pretrigger_count = 16'd0;
        channel_mask = 32'h1;
        pulse_arm();
        repeat (4) @(negedge clk);
        if (!config_error || busy || done)
            $fatal(1, "invalid configuration was not rejected");

        // A GPIO arm write stays asserted for many PL clocks. It must not rearm.
        reset_dut();
        capture_length = 1;
        pretrigger_count = 0;
        sample_divider = 0;
        trigger_mask = 0;
        channel_mask = 32'hffff_ffff;
        arm = 1;
        repeat (20) @(negedge clk);
        if (received_count != 1 || busy || !done)
            $fatal(1, "held arm retriggered a completed capture");

        // Fill the ring, wrap it, then use the final sample as the trigger.
        reset_dut();
        capture_length = DEPTH;
        pretrigger_count = DEPTH - 1;
        trigger_mask = 32'hffff_ffff;
        trigger_value = 20;
        m_axis_tready = 0;
        pulse_arm();
        for (int i = 1; i <= 20; i++) put_sample(i);
        repeat (5) @(negedge clk);
        if (!m_axis_tvalid || m_axis_tlast || m_axis_tdata !== 32'd13)
            $fatal(1, "no-post capture failed to present chronological first word");
        for (int i = 13; i <= 20; i++) begin
            repeat (3) @(negedge clk);
            if (!m_axis_tvalid || m_axis_tdata !== 32'(i) || m_axis_tlast !== (i == 20))
                $fatal(1, "AXIS stalled word %0d was missing or changed", i);
            m_axis_tready = 1;
            @(negedge clk); m_axis_tready = 0;
        end
        if (received_count != DEPTH || busy || !done || captured_count != DEPTH)
            $fatal(1, "full-depth capture did not complete");
        $display("PASS: pre/post trigger, divider/mask, invalid config, held arm, ring wrap and AXIS stalls");
        $finish;
    end
endmodule
