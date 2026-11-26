// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// Pack a *completed* acquisition for a future DMA stream. This is not the
// sampler: it consumes one already captured sample per input handshake.
module la_record_pack (
    input  logic        clk,
    input  logic        resetn,
    input  logic [31:0] s_data,
    input  logic [1:0]  s_width, // 0/1/2 => 8/16/32 selected bits; 3 treated as 32.
    input  logic        s_valid,
    input  logic        s_last,
    output logic        s_ready,
    output logic [63:0] m_data,
    output logic [7:0]  m_keep,
    output logic        m_valid,
    output logic        m_last,
    input  logic        m_ready
);
    logic              frame_open;
    logic [1:0]        width_latched;
    logic [63:0]       partial;
    logic [2:0]        used;
    logic [3:0]        width_bytes;
    logic [31:0]       sample_data;
    logic [3:0]        filled;
    logic [63:0]       packed_data;
    logic [8:0]        keep_mask;

    // No data from the next frame can overwrite a stalled output beat.
    assign s_ready = resetn && (!m_valid || m_ready);
    always_comb begin
        case (frame_open ? width_latched : s_width)
            2'd0: begin width_bytes = 4'd1; sample_data = {24'b0, s_data[7:0]}; end
            2'd1: begin width_bytes = 4'd2; sample_data = {16'b0, s_data[15:0]}; end
            default: begin width_bytes = 4'd4; sample_data = s_data; end
        endcase
        filled      = {1'b0, used} + width_bytes;
        packed_data = partial | ({32'b0, sample_data} << {used, 3'b000});
        keep_mask   = (9'd1 << filled) - 9'd1;
    end

    always_ff @(posedge clk) begin
        if (!resetn) begin
            frame_open    <= 1'b0;
            width_latched <= '0;
            partial       <= '0;
            used          <= '0;
            m_valid       <= 1'b0;
            m_last        <= 1'b0;
            m_data        <= '0;
            m_keep        <= '0;
        end else begin
            if (m_valid && m_ready)
                m_valid <= 1'b0;
            if (s_valid && s_ready) begin
                if (!frame_open)
                    width_latched <= s_width;
                frame_open <= !s_last;
                if (filled == 4'd8 || s_last) begin
                    m_data  <= packed_data;
                    m_keep  <= keep_mask[7:0];
                    m_last  <= s_last;
                    m_valid <= 1'b1;
                    partial <= '0;
                    used    <= '0;
                end else begin
                    partial <= packed_data;
                    used    <= filled[2:0];
                end
            end
        end
    end
endmodule
