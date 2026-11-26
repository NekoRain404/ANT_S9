`timescale 1ns/1ps
module tb_ddr_capture;
    logic clk = 0;
    always #5 clk = !clk;
    logic resetn = 0;
    logic [2:0] command_bits = 0;
    logic [15:0] sample_divider = 0, capture_length = 0, pretrigger_count = 0;
    logic [31:0] channel_mask = 0, trigger_mask = 0, trigger_value = 0, sample_inputs = 0;
    wire [31:0] status;
    wire [63:0] m_axis_tdata;
    wire [7:0] m_axis_tkeep;
    wire m_axis_tvalid, m_axis_tlast;
    logic m_axis_tready = 0;
    la_ddr_capture dut (.*);

    localparam logic [6:0] BUSY=1, SEALED=2, DRAINED=4, CANCELLED=8, ERROR=16;
    byte expected[$];
    logic sending = 0, ended = 0, was_stalled = 0;
    logic [72:0] held;
    logic [15:0] pattern = 16'h42ab;
    logic random_ready = 0;
    always @(negedge clk) if (random_ready) begin
        pattern = {pattern[14:0], pattern[15] ^ pattern[13] ^ pattern[12] ^ pattern[10]};
        m_axis_tready = pattern[0];
    end
    always @(posedge clk) if (resetn) begin : monitor
        byte next_byte;
        logic [7:0] keep;
        if (status[31:16] !== 16'h5344 || status[15:7] !== 0)
            $fatal(1, "invalid status signature/reserved bits %h", status);
        if (was_stalled && (!m_axis_tvalid || {m_axis_tlast,m_axis_tkeep,m_axis_tdata} !== held))
            $fatal(1, "AXIS beat changed under backpressure");
        was_stalled = m_axis_tvalid && !m_axis_tready;
        held = {m_axis_tlast,m_axis_tkeep,m_axis_tdata};
        if (m_axis_tvalid && (!sending || ended)) $fatal(1,"unrequested output");
        if (m_axis_tvalid && m_axis_tready) begin
            keep = 0;
            for (int lane = 0; lane < 8 && expected.size() != 0; lane++) begin
                next_byte = expected.pop_front();
                keep[lane] = 1;
                if (m_axis_tdata[lane*8+:8] !== next_byte)
                    $fatal(1, "incorrect payload byte, lane %0d: got %h expected %h",
                           lane, m_axis_tdata[lane*8+:8], next_byte);
            end
            if (m_axis_tkeep !== keep || m_axis_tlast !== (expected.size() == 0))
                $fatal(1,"bad TKEEP/TLAST");
            ended = m_axis_tlast;
        end
    end

    task automatic cmd(input logic [2:0] bits);
        @(negedge clk); command_bits = bits;
        @(negedge clk); command_bits = 0;
    endtask
    task automatic await_flags(input logic [4:0] flags);
        for (int i=0; i<6000; i++) begin
            if (status[4:0] === flags) return;
            @(negedge clk);
        end
        $fatal(1,"want flags %h, saw %h", flags, status);
    endtask

    function automatic logic [31:0] word_at(input int n);
        return 32'h9caaf111 * n + 32'h01234567;
    endfunction
    task automatic expect_word(input logic [31:0] word_in, mask, input int width);
        logic [31:0] packed_word;
        int j;
        packed_word=0; j=0;
        for (int i=0; i<32; i++) if (mask[i]) begin
            packed_word[j] = word_in[i];
            j++;
        end
        for (int i=0; i<width; i++) expected.push_back(packed_word[i*8+:8]);
    endtask

    task automatic frame(input logic [31:0] mask, input int width, length, prefill,
                         start_at, input bit cancel_sealed, input bit cancel_stalled,
                         input int divider = 0);
        logic [31:0] trig;
        @(negedge clk);
        capture_length=16'(length); pretrigger_count=16'(prefill); channel_mask=mask;
        sample_divider=16'(divider);
        trig=word_at(start_at+prefill);
        trigger_mask='1; trigger_value=trig; sample_inputs=~trig;
        cmd(1);
        // Change all GPIO configuration after ARM: the acquisition must use its snapshot.
        capture_length=0; pretrigger_count=8192; channel_mask=0; trigger_mask=0;
        trigger_value=~trig; sample_divider=200;
        // Include one acquisition where the ring wraps before the trigger.
        repeat (start_at > 1000 ? start_at : 50) @(negedge clk);
        for (int i=0; i<length; i++) begin
            sample_inputs=word_at(start_at+i);
            repeat (divider + 1) @(negedge clk);
        end
        await_flags(BUSY | SEALED);
        if (status[6:5] !== (width==1 ? 2'd0 : width==2 ? 2'd1 : 2'd2))
            $fatal(1,"incorrect width %h",status);
        repeat (4) @(negedge clk);
        if (cancel_sealed) begin
            cmd(3'b110); // cancel takes priority over emit
            await_flags(CANCELLED);
        end else begin
            for (int i=0; i<length; i++) expect_word(word_at(start_at+i),mask,width);
            sending=1; ended=0;
            cmd(4);
            if (cancel_stalled) begin
                wait(m_axis_tvalid);
                cmd(3'b011); // ignored: no abort or rearm after emission starts
                repeat (10) @(negedge clk);
                if (status[4:0] !== BUSY) $fatal(1,"changed phase during stalled output");
            end
            @(posedge clk); #1; random_ready=1;
            await_flags(DRAINED);
            if (!ended || expected.size()!=0) $fatal(1,"drained before full packet handshake");
            random_ready=0; m_axis_tready=0; sending=0;
        end
        sample_divider=0;
    endtask

    initial begin
        repeat (4) @(negedge clk);
        resetn=1;
        cmd(4); await_flags(0); // emit while idle is not queued
        cmd(1); await_flags(ERROR); // all-zero configuration
        capture_length=1025; channel_mask=1; cmd(1); await_flags(ERROR);
        capture_length=2; pretrigger_count=2; cmd(1); await_flags(ERROR);
        pretrigger_count=0; capture_length=5; channel_mask=32'h80000003;
        trigger_mask='1; trigger_value='1;
        sample_inputs=0;
        cmd(1); cmd(2); await_flags(CANCELLED); // cancel during map preparation
        cmd(1); repeat (100) @(negedge clk); await_flags(BUSY);
        cmd(4); repeat (2) @(negedge clk); await_flags(BUSY); // early emit is not queued
        cmd(2); await_flags(CANCELLED); // cancel while waiting for trigger
        frame(32'h80000001,1,1,0,11,1,0);
        for (int n=1;n<=8;n++) frame(32'h810102a1,1,n,0,999,0,n==1);
        for (int n=1;n<=4;n++) frame(32'hc16580a7,2,n,0,340,0,0);
        frame(32'hff000000,1,17,3,10,0,0,3);
        frame(32'hff000001,2,7,1,11,0,0);
        frame(32'hffff0000,2,7,3,11,0,0);
        frame(32'hffff0001,4,7,2,11,0,0);
        frame(32'hfffffffe,4,1,0,12,0,0);
        frame('1,4,1024,7,1040,0,1);
        $display("PASS: DDR capture cancellation, width/mapping, BRAM wrap and AXIS framing");
        $finish;
    end
    initial begin
        #1000000;
        $fatal(1, "simulation watchdog");
    end
endmodule
