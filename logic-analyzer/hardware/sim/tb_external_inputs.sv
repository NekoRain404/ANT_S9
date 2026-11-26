`timescale 1ns/1ps
module tb_external_inputs;
    logic osc = 0;
    logic [31:0] pins = 0;
    wire sample_clk;
    wire [31:0] early_sample, late_sample;
    always #5 osc = ~osc;
    la_external_inputs dut (.*);

    // Observe the same stable pair that the sampler would see at its edge.
    // Use different values on every physical edge to catch a half-cycle swap
    // or a Q1 and Q2 drawn from different oscillator periods.
    logic [31:0] consumed_a, consumed_b;
    always @(posedge sample_clk) begin
        consumed_a <= early_sample;
        consumed_b <= late_sample;
    end
    function automatic logic [31:0] test_word(input int n);
        return (32'ha31fc662 ^ (32'habe19fc7 * (n+13))) + (n << 25);
    endfunction
    initial begin
        #200; // past glbl.GSR
        for (int i = 0; i < 34; i++) begin
            @(negedge osc); #1; pins = test_word(i*2);
            @(posedge osc); #1;
            if (i >= 2) begin
                if (early_sample !== test_word((i-1)*2) || late_sample !== test_word((i-1)*2+1))
                    $fatal(1,"IDDR Q1/Q2 are not previous period rise/fall, pair=%0d got=%h/%h", i, early_sample, late_sample);
                if (consumed_a !== test_word((i-2)*2) || consumed_b !== test_word((i-2)*2+1))
                    $fatal(1,"consumer saw mismatched pair, pair=%0d got=%h/%h", i, consumed_a, consumed_b);
            end
            pins = test_word(i*2+1);
        end
        $display("PASS: external inputs UNISIM 32 lanes, 32 consecutive chronological DDR pairs at the consumer");
        $finish;
    end
    initial begin #2_000; $fatal(1,"external inputs simulation timeout"); end
endmodule
