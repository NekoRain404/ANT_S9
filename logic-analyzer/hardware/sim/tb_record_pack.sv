`timescale 1ns/1ps
module tb_record_pack;
    logic clk=0;
    always #10 clk=~clk;
    logic resetn=0;
    logic [31:0] s_data=0;
    logic [1:0] s_width=0;
    logic s_valid=0, s_last=0, s_ready;
    logic [63:0] m_data;
    logic [7:0] m_keep;
    logic m_valid, m_last, m_ready=0;
    logic throttle=1;
    logic [15:0] prng=16'hb562;
    logic pending=0;
    logic [72:0] held;
    int write_q=0, read_q=0;
    typedef struct packed {
        logic [63:0] data;
        logic [7:0] keep;
        logic last;
    } beat_t;
    beat_t expected[0:4095];
    beat_t actual;

    la_record_pack dut(.*);

    always @(negedge clk) begin
        prng <= {prng[14:0],prng[15]^prng[13]^prng[12]^prng[10]};
        m_ready <= resetn && throttle && prng[1:0]!=0;
    end

    always @(posedge clk) begin
        actual = {m_data,m_keep,m_last};
        if (!resetn) pending=0;
        else begin
            if (pending && (!m_valid || actual!==held))
                $fatal(1,"output changed under backpressure");
            pending = m_valid && !m_ready;
            held = actual;
            if (m_valid && m_ready) begin
                if (read_q>=write_q || actual!==expected[read_q])
                    $fatal(1,"bad packed beat %0d: got %h expected %h",read_q,actual,expected[read_q]);
                read_q++;
            end
        end
    end

    function automatic logic [31:0] sample(input int i,input int seed);
        sample=(32'hdeadbeef ^ (32'h7fc3ab91 * (i+seed)));
    endfunction

    task automatic frame(input int bytes_per_word,input int length,input int seed);
        beat_t reference_beat;
        logic [31:0] word_bits;
        logic [1:0] mode;
        int position;
        reference_beat='0;
        position=0;
        mode=(bytes_per_word==1)?0:((bytes_per_word==2)?1:2);
        for (int i=0; i<length; i++) begin
            word_bits=sample(i,seed);
            for (int b=0; b<bytes_per_word; b++) begin
                reference_beat.data[8*position+:8]=word_bits[b*8+:8];
                reference_beat.keep[position]=1;
                position++;
            end
            if (position==8 || i==length-1) begin
                reference_beat.last=(i==length-1);
                expected[write_q]=reference_beat;
                write_q++;
                position=0;
                reference_beat='0;
            end
        end
        for (int i=0; i<length; i++) begin
            @(negedge clk);
            s_width=(i==0)?mode:(mode^2'b11); // Once a frame begins, width is latched.
            s_valid=1;
            s_data=sample(i,seed);
            s_last=(i==length-1);
            do @(posedge clk); while (!s_ready);
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        @(posedge clk); #1; resetn=1;
        for (int mode=0; mode<3; mode++) begin
            for (int length=1; length<=19; length++)
                frame(1<<mode,length,length*(mode+1));
            frame(1<<mode,1024,785);
            frame(1<<mode,1023,145);
        end
        @(negedge clk); s_valid=0;
        wait (read_q==write_q);
        repeat (5) @(negedge clk);
        // Reset while a complete last beat cannot be sent. No stale valid may
        // appear in the next frame when both endpoints are restarted.
        throttle=0;
        repeat (2) @(negedge clk);
        frame(1,1,123);
        @(negedge clk); s_valid=0; resetn=0;
        repeat (3) @(negedge clk);
        if (m_valid) $fatal(1,"stale beat after reset");
        write_q=read_q;
        @(posedge clk); #1; resetn=1; throttle=1;
        frame(4,3,621);
        @(negedge clk); s_valid=0;
        wait (read_q==write_q);
        repeat (10) @(negedge clk);
        $display("PASS: packed 8/16/32-bit records, chronological byte order, TKEEP/TLAST, stalls and reset");
        $finish;
    end
    initial begin
        #1_000_000;
        $fatal(1,"record pack timeout");
    end
endmodule
