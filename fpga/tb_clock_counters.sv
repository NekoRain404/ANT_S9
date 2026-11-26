`timescale 1ns/1ps
module tb_clock_counters;
    reg osc_y2 = 0, osc_y3 = 0, axi_clk = 0, resetn = 1;
    reg run_y3 = 0;
    wire [31:0] count_y2, count_y3;
    always #5 osc_y2 = ~osc_y2;
    always #7 if (run_y3) osc_y3 = ~osc_y3;
    always #9 axi_clk = ~axi_clk;
    clock_counters #(.CYCLES(20)) dut (.*);

    initial begin
        #1 resetn = 0;
        #70 resetn = 1;
        // Y2 is running and Y3 is intentionally stopped.
        #560;
        if (count_y2 !== 2 || count_y3 !== 0)
            $fatal(1, "Y2-only phase: %0d / %0d", count_y2, count_y3);
        run_y3 = 1;
        #925;
        if (count_y2 !== 7 || count_y3 !== 3)
            $fatal(1, "Both running: %0d / %0d", count_y2, count_y3);
        resetn = 0;
        #90;
        if (count_y2 !== 0 || count_y3 !== 0)
            $fatal(1, "Counters did not reset");
        resetn = 1;
        #420;
        if (count_y2 !== 1 || count_y3 !== 1)
            $fatal(1, "Restart: %0d / %0d", count_y2, count_y3);
        $display("PASS: independent oscillator counters");
        $finish;
    end
endmodule
