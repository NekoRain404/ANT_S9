`timescale 1ns/1ps
module capture_core #(
    parameter integer DEPTH = 1024
) (
    input  logic        clk,
    input  logic        resetn,
    input  logic        arm,
    input  logic [15:0] sample_divider,
    input  logic [31:0] channel_mask,
    input  logic [31:0] trigger_mask,
    input  logic [31:0] trigger_value,
    input  logic [15:0] capture_length,
    input  logic [15:0] pretrigger_count,
    input  logic [31:0] sample_inputs,
    output logic        busy,
    output logic        done,
    output logic        config_error,
    output logic [15:0] captured_count,
    output logic [31:0] m_axis_tdata,
    output logic        m_axis_tvalid,
    input  logic        m_axis_tready,
    output logic        m_axis_tlast
);
    localparam integer PTR_WIDTH = $clog2(DEPTH);

    typedef enum logic [2:0] {IDLE, WAIT_TRIGGER, CAPTURE_POST, STREAM_PRIME, STREAM_OUT} state_t;
    state_t state;

    (* ram_style = "block" *) logic [31:0] sample_mem [0:DEPTH-1];
    logic [PTR_WIDTH-1:0] write_ptr, first_ptr, read_ptr;
    logic [15:0] prefill_count, divider_count, stream_remaining, post_remaining;
    logic arm_prev;

    wire [31:0] masked_sample = sample_inputs & channel_mask;
    wire sample_tick = (state == WAIT_TRIGGER || state == CAPTURE_POST) &&
                       (divider_count >= sample_divider);
    wire trigger_match = ((sample_inputs & trigger_mask) ==
                          (trigger_value & trigger_mask));
    wire advance = m_axis_tvalid && m_axis_tready;
    wire read_enable = (state == STREAM_PRIME) || (advance && !m_axis_tlast);
    wire [PTR_WIDTH-1:0] read_address = (state == STREAM_PRIME) ? first_ptr : read_ptr;

    assign busy = (state != IDLE);
    assign m_axis_tvalid = (state == STREAM_OUT);
    assign m_axis_tlast = m_axis_tvalid && (stream_remaining == 1);

    // One synchronous read port, one write port; no reset on the RAM data.
    // Data is held while the consumer stalls, and inaccessible while invalid.
    always_ff @(posedge clk) begin
        if (resetn && sample_tick)
            sample_mem[write_ptr] <= masked_sample;
        if (resetn && read_enable)
            m_axis_tdata <= sample_mem[read_address];
    end

    always_ff @(posedge clk) begin
        if (!resetn) begin
            state            <= IDLE;
            arm_prev         <= 1'b0;
            write_ptr        <= '0;
            first_ptr        <= '0;
            read_ptr         <= '0;
            prefill_count    <= '0;
            divider_count    <= '0;
            stream_remaining <= '0;
            post_remaining   <= '0;
            captured_count   <= '0;
            done             <= 1'b0;
            config_error     <= 1'b0;
        end else begin
            arm_prev <= arm;
            case (state)
                IDLE: if (arm && !arm_prev) begin
                    done           <= 1'b0;
                    captured_count <= 16'd0;
                    if (capture_length == 0 || capture_length > DEPTH ||
                        pretrigger_count >= capture_length || channel_mask == 0) begin
                        config_error <= 1'b1;
                    end else begin
                        config_error  <= 1'b0;
                        state         <= WAIT_TRIGGER;
                        write_ptr     <= '0;
                        prefill_count <= 16'd0;
                        divider_count <= 16'd0;
                    end
                end
                WAIT_TRIGGER, CAPTURE_POST: if (sample_tick) begin
                    divider_count <= 16'd0;
                    write_ptr <= write_ptr + 1'b1;
                    if (state == WAIT_TRIGGER) begin
                        if (prefill_count < pretrigger_count)
                            prefill_count <= prefill_count + 1'b1;
                        if (prefill_count >= pretrigger_count && trigger_match) begin
                            first_ptr <= write_ptr - PTR_WIDTH'(pretrigger_count);
                            captured_count <= pretrigger_count + 1'b1;
                            post_remaining <= capture_length - pretrigger_count - 1'b1;
                            stream_remaining <= capture_length;
                            // Handles one sample as well as a full pretrigger ring.
                            if (pretrigger_count + 16'd1 == capture_length)
                                state <= STREAM_PRIME;
                            else
                                state <= CAPTURE_POST;
                        end
                    end else begin
                        captured_count <= captured_count + 1'b1;
                        post_remaining <= post_remaining - 1'b1;
                        if (post_remaining == 1)
                            state <= STREAM_PRIME;
                    end
                end else begin
                    divider_count <= divider_count + 1'b1;
                end
                STREAM_PRIME: begin
                    read_ptr <= first_ptr + 1'b1;
                    state <= STREAM_OUT;
                end
                STREAM_OUT: if (advance) begin
                    if (m_axis_tlast) begin
                        // DONE means the complete packet has been accepted by the FIFO.
                        done <= 1'b1;
                        state <= IDLE;
                    end else begin
                        read_ptr <= read_ptr + 1'b1;
                        stream_remaining <= stream_remaining - 1'b1;
                    end
                end
                default: state <= IDLE;
            endcase
        end
    end

    initial begin
        if (DEPTH < 2 || DEPTH > 32768 || (DEPTH & (DEPTH - 1)) != 0)
            $error("DEPTH must be a power of two between 2 and 32768");
    end
endmodule
