`timescale 1ns/1ps
// Count one event per second on each populated 100 MHz input. Only a toggle
// crosses into the PS FCLK domain; the 32-bit counters never cross domains.
module clock_tick #(
    parameter integer CYCLES = 100_000_000
)(
    input  wire osc,
    input  wire axi_clk,
    input  wire resetn,
    output reg [31:0] count
);
    localparam integer WIDTH = (CYCLES > 1) ? $clog2(CYCLES) : 1;
    localparam [WIDTH-1:0] LAST = CYCLES - 1;
    (* ASYNC_REG = "TRUE" *) reg [1:0] osc_reset_sync;
    reg [WIDTH-1:0] divider;
    reg tick;
    (* ASYNC_REG = "TRUE" *) reg tick_meta, tick_sync;
    reg tick_prev;

    always @(posedge osc or negedge resetn) begin
        if (!resetn) osc_reset_sync <= 2'b00;
        else         osc_reset_sync <= {osc_reset_sync[0], 1'b1};
    end

    always @(posedge osc or negedge osc_reset_sync[1]) begin
        if (!osc_reset_sync[1]) begin
            divider <= {WIDTH{1'b0}};
            tick <= 1'b0;
        end else if (divider == LAST) begin
            divider <= {WIDTH{1'b0}};
            tick <= ~tick;
        end else begin
            divider <= divider + 1'b1;
        end
    end

    always @(posedge axi_clk) begin
        if (!resetn) begin
            tick_meta <= 1'b0;
            tick_sync <= 1'b0;
            tick_prev <= 1'b0;
            count <= 32'b0;
        end else begin
            tick_meta <= tick;
            tick_sync <= tick_meta;
            tick_prev <= tick_sync;
            if (tick_sync ^ tick_prev) count <= count + 1'b1;
        end
    end
endmodule

module clock_counters #(
    parameter integer CYCLES = 100_000_000
)(
    input wire osc_y2,
    input wire osc_y3,
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_RESET resetn" *)
    input wire axi_clk,
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire resetn,
    output wire [31:0] count_y2,
    output wire [31:0] count_y3
);
    clock_tick #(.CYCLES(CYCLES)) y2 (osc_y2, axi_clk, resetn, count_y2);
    clock_tick #(.CYCLES(CYCLES)) y3 (osc_y3, axi_clk, resetn, count_y3);
endmodule
