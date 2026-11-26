// SPDX-License-Identifier: GPL-2.0-only
`timescale 1ns/1ps
// Exact synthesized AXI DMA IP with a deliberately throttled RAM model.
// S9_HP32 additionally instantiates the generated HP downsizer/AXI3 bridge.
// The GP interconnect, processing system and physical DDR are not modeled.
module tb_ddr_s2mm;
    logic clk=0, resetn=0;
    always #10 clk = !clk;
    logic [2:0] command_bits=0;
    logic [15:0] sample_divider=0, capture_length=0, pretrigger_count=0;
    logic [31:0] channel_mask=0, trigger_mask=0, trigger_value=0, sample_inputs=32'h89abcdef;
    wire [31:0] status;
    wire [63:0] m_axis_tdata;
    wire [7:0] m_axis_tkeep;
    wire m_axis_tvalid, m_axis_tlast, m_axis_tready;
`ifdef S9_EXTERNAL
    logic ext_osc=0;
    always #5.037 ext_osc = !ext_osc;
    wire [31:0] ext_data = sample_inputs;
    wire [31:0] window_config = {pretrigger_count, capture_length};
    wire [31:0] metadata;
    la_external_capture_bd source (.*);
    localparam logic [15:0] STATUS_ID = 16'h5345;
    localparam logic [4:0] DRAINED_STATUS = 5'b01000;
`else
    la_ddr_capture source (.*);
    localparam logic [15:0] STATUS_ID = 16'h5344;
    localparam logic [4:0] DRAINED_STATUS = 5'b00100;
`endif

    logic ctl_awvalid=0, ctl_wvalid=0, ctl_arvalid=0, ctl_bready=0, ctl_rready=0;
    wire ctl_awready, ctl_wready, ctl_bvalid, ctl_arready, ctl_rvalid;
    logic [9:0] ctl_awaddr=0, ctl_araddr=0;
    logic [31:0] ctl_wdata=0;
    wire [31:0] ctl_rdata;
    wire [1:0] ctl_bresp, ctl_rresp;
    wire [31:0] dma_awaddr;
    wire [7:0] dma_awlen, dma_wstrb;
    wire [2:0] dma_awsize, dma_awprot;
    wire [3:0] dma_awcache;
    wire [1:0] dma_awburst, dma_bresp;
    wire [63:0] dma_wdata;
    wire dma_awvalid, dma_awready, dma_wvalid, dma_wready, dma_wlast, dma_bready, dma_bvalid;
`ifdef S9_HP32
    localparam int LANES=4, AWLEN_BITS=4;
`else
    localparam int LANES=8, AWLEN_BITS=8;
`endif
    wire [31:0] awaddr;
    wire [AWLEN_BITS-1:0] awlen;
    wire [LANES-1:0] wstrb;
    wire [2:0] awsize;
    wire [1:0] awburst;
    wire [LANES*8-1:0] wdata;
    wire awvalid, awready, wvalid, wready, wlast, bready;
    logic bvalid=0;
    logic inject_slave_error=0;
    wire [1:0] bresp = inject_slave_error ? 2'b10 : 2'b00;
`ifdef S9_HP32
    ddr_system_hp_0 bridge (
        .ACLK(clk), .ARESETN(resetn), .S00_ACLK(clk), .S00_ARESETN(resetn),
        .M00_ACLK(clk), .M00_ARESETN(resetn),
        .S00_AXI_awaddr(dma_awaddr), .S00_AXI_awlen(dma_awlen), .S00_AXI_awsize(dma_awsize),
        .S00_AXI_awburst(dma_awburst), .S00_AXI_awcache(dma_awcache), .S00_AXI_awprot(dma_awprot),
        .S00_AXI_awvalid(dma_awvalid), .S00_AXI_awready(dma_awready),
        .S00_AXI_wdata(dma_wdata), .S00_AXI_wstrb(dma_wstrb), .S00_AXI_wlast(dma_wlast),
        .S00_AXI_wvalid(dma_wvalid), .S00_AXI_wready(dma_wready),
        .S00_AXI_bresp(dma_bresp), .S00_AXI_bvalid(dma_bvalid), .S00_AXI_bready(dma_bready),
        .M00_AXI_awaddr(awaddr), .M00_AXI_awlen(awlen), .M00_AXI_awsize(awsize),
        .M00_AXI_awburst(awburst), .M00_AXI_awvalid(awvalid), .M00_AXI_awready(awready),
        .M00_AXI_wdata(wdata), .M00_AXI_wstrb(wstrb), .M00_AXI_wlast(wlast),
        .M00_AXI_wvalid(wvalid), .M00_AXI_wready(wready),
        .M00_AXI_bresp(bresp), .M00_AXI_bvalid(bvalid), .M00_AXI_bready(bready)
    );
`else
    assign {awaddr,awlen,awsize,awburst,awvalid} = {dma_awaddr,dma_awlen,dma_awsize,dma_awburst,dma_awvalid};
    assign {wdata,wstrb,wlast,wvalid} = {dma_wdata,dma_wstrb,dma_wlast,dma_wvalid};
    assign {dma_awready,dma_wready,dma_bvalid,dma_bresp,bready} = {awready,wready,bvalid,bresp,dma_bready};
`endif
    ddr_system_dma_0 dma (
        .s_axi_lite_aclk(clk), .m_axi_s2mm_aclk(clk), .axi_resetn(resetn),
        .s_axi_lite_awaddr(ctl_awaddr), .s_axi_lite_awvalid(ctl_awvalid), .s_axi_lite_awready(ctl_awready),
        .s_axi_lite_wdata(ctl_wdata), .s_axi_lite_wvalid(ctl_wvalid), .s_axi_lite_wready(ctl_wready),
        .s_axi_lite_bresp(ctl_bresp), .s_axi_lite_bvalid(ctl_bvalid), .s_axi_lite_bready(ctl_bready),
        .s_axi_lite_araddr(ctl_araddr), .s_axi_lite_arvalid(ctl_arvalid), .s_axi_lite_arready(ctl_arready),
        .s_axi_lite_rdata(ctl_rdata), .s_axi_lite_rresp(ctl_rresp), .s_axi_lite_rvalid(ctl_rvalid),
        .s_axi_lite_rready(ctl_rready),
        .m_axi_s2mm_awaddr(dma_awaddr), .m_axi_s2mm_awlen(dma_awlen), .m_axi_s2mm_awsize(dma_awsize),
        .m_axi_s2mm_awburst(dma_awburst), .m_axi_s2mm_awcache(dma_awcache), .m_axi_s2mm_awprot(dma_awprot),
        .m_axi_s2mm_awvalid(dma_awvalid), .m_axi_s2mm_awready(dma_awready),
        .m_axi_s2mm_wdata(dma_wdata), .m_axi_s2mm_wstrb(dma_wstrb), .m_axi_s2mm_wlast(dma_wlast),
        .m_axi_s2mm_wvalid(dma_wvalid), .m_axi_s2mm_wready(dma_wready),
        .m_axi_s2mm_bresp(dma_bresp), .m_axi_s2mm_bvalid(dma_bvalid), .m_axi_s2mm_bready(dma_bready),
        .s_axis_s2mm_tdata(m_axis_tdata), .s_axis_s2mm_tkeep(m_axis_tkeep),
        .s_axis_s2mm_tvalid(m_axis_tvalid), .s_axis_s2mm_tready(m_axis_tready),
        .s_axis_s2mm_tlast(m_axis_tlast)
    );

    localparam int DEST=32'hfe0, RAM_BYTES=16*1024;
    localparam byte SENTINEL=8'h3c;
    byte ram [RAM_BYTES];
    bit written [RAM_BYTES];
    int ticks=0, beats=0, addr=0, stride=0, response_delay=0;
    int accepted_bytes=0, expected_bytes=0;
    bit frame_active=0;
    assign awready = resetn && beats==0 && !bvalid && response_delay==0 && ticks%4!=0;
    assign wready = resetn && beats>0 && ticks%5<2;
    always @(posedge clk) if (resetn) begin : memory_model
        int byte_addr;
        ticks <= ticks + 1;
        if (!frame_active && (awvalid || wvalid || dma_awvalid || dma_wvalid))
            $fatal(1,"unexpected write outside emission");
        if (awvalid && awready) begin
            if (!frame_active || awaddr<DEST || awburst!==2'b01 || awsize>$clog2(LANES) || int'(awlen)>=16 ||
                32'({20'b0,awaddr[11:0]}) + ((int'(awlen)+1)<<awsize)>4096)
                $fatal(1,"unexpected AW addr=%h len=%h size=%h",awaddr,awlen,awsize);
            addr <= int'(awaddr);
            stride <= 1<<awsize;
            beats <= int'(awlen)+1;
        end
        if (wvalid && wready) begin
            if (wlast !== (beats==1)) $fatal(1,"unexpected WLAST");
            for (int lane=0; lane<LANES; lane++) if (wstrb[lane]) begin
                byte_addr = (addr & ~(LANES-1)) + lane;
                if (byte_addr < DEST || byte_addr >= DEST+expected_bytes)
                    $fatal(1,"DMA wrote outside its payload: %h",byte_addr);
                if (written[byte_addr]) $fatal(1,"DMA wrote a byte twice: %h",byte_addr);
                written[byte_addr] = 1;
                ram[byte_addr] = wdata[lane*8+:8];
                accepted_bytes++;
            end
            addr <= addr + stride;
            beats <= beats - 1;
            if (wlast) response_delay <= 12;
        end
        if (bvalid && bready) bvalid <= 0;
        if (response_delay != 0) begin
            response_delay <= response_delay - 1;
            if (response_delay==1) bvalid <= 1;
        end
    end

    task automatic write_reg(input logic [9:0] offset, input logic [31:0] value);
        @(negedge clk);
        ctl_awaddr=offset; ctl_awvalid=1; ctl_wdata=value; ctl_wvalid=1;
        fork
            begin do @(posedge clk); while (ctl_awready!==1); @(negedge clk); ctl_awvalid=0; end
            begin do @(posedge clk); while (ctl_wready!==1); @(negedge clk); ctl_wvalid=0; end
        join
        ctl_bready=1;
        do @(posedge clk); while (ctl_bvalid!==1);
        if (ctl_bresp!==0) $fatal(1,"AXI-Lite write failed at %h",offset);
        @(negedge clk); ctl_bready=0;
    endtask

    task automatic read_reg(input logic [9:0] offset, output logic [31:0] value);
        @(negedge clk); ctl_araddr=offset; ctl_arvalid=1;
        do @(posedge clk); while (ctl_arready!==1);
        @(negedge clk); ctl_arvalid=0; ctl_rready=1;
        do @(posedge clk); while (ctl_rvalid!==1);
        if (ctl_rresp!==0) $fatal(1,"AXI-Lite read failed at %h",offset);
        value=ctl_rdata;
        @(negedge clk); ctl_rready=0;
    endtask

    task automatic cmd(input logic [2:0] bits);
        @(negedge clk); command_bits=bits;
        @(negedge clk); command_bits=0;
    endtask

    localparam logic [9:0] S2MM_DMACR='h30, S2MM_DMASR='h34, S2MM_DA='h48, S2MM_LENGTH='h58;
    bit has_completed=0;
    task automatic start_channel;
        logic [31:0] value;
        read_reg(S2MM_DMASR, value);
        if ((value & 32'h00004773) !== (has_completed ? 32'h2 : 32'h1))
            $fatal(1,"unexpected initial DMA state %h",value);
        if (has_completed && value[12]!==1) $fatal(1,"expected previous IOC");
        write_reg(S2MM_DMASR,32'h7000);
        write_reg(S2MM_DMACR,32'h1001);
        do begin
            read_reg(S2MM_DMASR,value);
            if ((value & 32'h00004770) !== 0) $fatal(1,"DMA setup error %h",value);
        end while (value[0]!==0);
        if (value[12]!==0) $fatal(1,"stale IOC %h",value);
    endtask

    task automatic run(input int count, bytes_per_sample, input logic [31:0] mask, expected_word,
                       input bit over_capacity=0);
        logic [31:0] dma_status, received;
        byte expected;
        for (int i=0; i<RAM_BYTES; i++) begin ram[i]=SENTINEL; written[i]=0; end
        accepted_bytes=0; expected_bytes=count*bytes_per_sample;
        channel_mask=mask; capture_length=16'(count);
        cmd(1);
        do @(negedge clk); while (status[4:0]!==5'b00011);
`ifdef S9_EXTERNAL
        if (metadata !== {19'b0,11'(count),2'(bytes_per_sample == 4 ? 2 : bytes_per_sample == 2 ? 1 : 0)})
            $fatal(1,"external sample count/profile mismatch: metadata=%h",metadata);
`endif
        repeat (15) @(negedge clk);
        start_channel();
        write_reg(S2MM_DA, 32'(DEST));
        write_reg(S2MM_LENGTH, over_capacity ? 4096 : 32'(expected_bytes));
        repeat (12) @(negedge clk);
        frame_active=1;
        cmd(4);
        do begin
            read_reg(S2MM_DMASR, dma_status);
            if ((dma_status & 32'h00004771) !== 0) $fatal(1,"S2MM status error %h",dma_status);
        end while (dma_status[12]!==1 || dma_status[1]!==1);
        frame_active=0;
        has_completed=1;
        do @(negedge clk); while (status[4:0] !== DRAINED_STATUS);
        if (bvalid || beats!=0 || response_delay!=0)
            $fatal(1,"completion with pending stream/burst");
        read_reg(S2MM_LENGTH, received);
        if (received !== 32'(expected_bytes) || accepted_bytes!=expected_bytes)
            $fatal(1,"byte count register=%0d written=%0d expected=%0d",received,accepted_bytes,expected_bytes);
        for (int i=0; i<RAM_BYTES; i++) begin
            expected = (i<DEST || i>=DEST+expected_bytes) ? SENTINEL :
                       expected_word[((i-DEST)%bytes_per_sample)*8+:8];
            if (ram[i] !== expected)
                $fatal(1,"memory mismatch at %h: got %h expected %h",i,ram[i],expected);
        end
    endtask

    initial begin
        repeat (30) @(negedge clk);
        resetn=1;
        repeat (25) @(negedge clk);
        if (status[31:16] !== STATUS_ID) $fatal(1,"unexpected capture ABI: %h",status);
        for (int n=1; n<=8; n++) run(n,1,32'hff000000,32'h89);
        run(35,2,32'h0000ffff,32'hcdef);
        run(1023,4,32'hffffffff,32'h89abcdef);
        run(1024,4,32'hffffffff,32'h89abcdef);
        run(3,1,32'hff000000,32'h89,1);
        begin : fault_case
            logic [31:0] dma_status;
            // A slave can respond with an error after consuming data. The
            // transaction must not be treated as a valid capture or silently retried.
            inject_slave_error=1;
            expected_bytes=1; accepted_bytes=0; ram[DEST]=SENTINEL; written[DEST]=0;
            capture_length=1; channel_mask=32'h000000ff;
            cmd(1);
            do @(negedge clk); while (status[4:0]!==5'b00011);
            start_channel();
            write_reg(S2MM_DA,32'(DEST));
            write_reg(S2MM_LENGTH,1);
            frame_active=1;
            cmd(4);
            do read_reg(S2MM_DMASR,dma_status); while ((dma_status & 32'h4021)!==32'h4021);
            do @(negedge clk); while (status[4:0] !== DRAINED_STATUS);
            if (ram[DEST]!==8'hef || accepted_bytes!=1)
                $fatal(1,"SLVERR must be visible even for an already drained stream");
        end
        $display("PASS: S2MM netlist, %0d-bit memory, ABI %h, 12 DMA records, exact lengths, repeated IOC, capacity readback, short tails, 4KiB boundary, guards and SLVERR", LANES*8, STATUS_ID);
        $finish;
    end
    initial begin
        #1000000;
        $fatal(1,"S2MM watchdog, status=%h awvalid=%b wvalid=%b",status,awvalid,wvalid);
    end
endmodule
