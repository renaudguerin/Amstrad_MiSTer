// B8-6 integration oracle: a selected pixel and all four metadata bits must
// cross color_mix's one-ce_pix boundary together, then gamma_corr's two
// rising-ce stages. This is a production pipeline contract, not a CRTC rule.
module video_color_test;
reg clk=0;
always #5 clk=~clk;
reg ce16=0, hq=0, fs=0, plus=1;
reg [1:0] mode=0;
reg [2:0] mix=0;
reg [3:0] r=0,g=0,b=0,meta=0;
// B6 raw vertical-blank tag. It must ride the same ce_pix boundary as the
// pixel beside it on every route, and must leave the metadata tuple alone.
reg tag=0, mask_drive=0;
wire ce;
wire [23:0] rgb;
wire [3:0] converted_meta;
amstrad_video_color dut(.CLK_VIDEO(clk),.ce_16(ce16),.hq2x(hq),
    .pixel_vblank(tag),
    .pixel_rate_select(fs),.plus_mode(plus),.mode(mode),.mix(mix),
    .r4(r),.g4(g),.b4(b),.hs(meta[3]),.vs(meta[2]),.hbl(meta[1]),.vbl(meta[0]),
    .ce_pix(ce),.R_out(rgb[23:16]),.G_out(rgb[15:8]),.B_out(rgb[7:0]),
    .HSync(converted_meta[3]),.VSync(converted_meta[2]),
    .HBlank(converted_meta[1]),.VBlank(converted_meta[0]));
reg gamma_en=0, gamma_wr=0;
reg [9:0] gamma_addr=0;
reg [7:0] gamma_value=0;
wire [23:0] out_rgb;
wire [3:0] out_meta;
gamma_corr gamma_dut(.clk_sys(clk),.clk_vid(clk),.ce_pix(ce),
    .gamma_en(gamma_en),.gamma_wr(gamma_wr),.gamma_wr_addr(gamma_addr),.gamma_value(gamma_value),
    .RGB_in(rgb),.HSync(converted_meta[3]),.VSync(converted_meta[2]),
    .HBlank(converted_meta[1]),.VBlank(converted_meta[0]),.RGB_out(out_rgb),
    .HSync_out(out_meta[3]),.VSync_out(out_meta[2]),.HBlank_out(out_meta[1]),.VBlank_out(out_meta[0]));

// Sorgelig's GA and ASIC RGB values from upstream 6c2c39b6:rtl/color_mix.sv,
// indexed by firmware ink. Each row holds green and red fixed as blue varies.
localparam logic [23:0] GA_RGB [0:26] = '{
    24'h000201, 24'h00026B, 24'h0C02F4,
    24'h6C0201, 24'h690268, 24'h6C02F2,
    24'hF30506, 24'hF00268, 24'hF302F4,
    24'h027801, 24'h007868, 24'h0C7BF4,
    24'h6E7B01, 24'h6E7D6B, 24'h6E7BF6,
    24'hF37D0D, 24'hF37D6B, 24'hFA80F9,
    24'h02F001, 24'h00F36B, 24'h0FF3F2,
    24'h71F504, 24'h71F36B, 24'h71F3F4,
    24'hF3F30D, 24'hF3F36D, 24'hFFF3F9
};
localparam logic [23:0] ASIC_RGB [0:26] = '{
    24'h020702, 24'h050663, 24'h0507F1,
    24'h670600, 24'h680764, 24'h6807F1,
    24'hFD0704, 24'hFF0764, 24'hFD07F2,
    24'h046703, 24'h046764, 24'h0567F1,
    24'h686704, 24'h686764, 24'h6867F1,
    24'hFD6704, 24'hFD6763, 24'hFD67F1,
    24'h04F502, 24'h04F562, 24'h04F5F1,
    24'h68F500, 24'h68F564, 24'h68F5F1,
    24'hFEF504, 24'hFDF563, 24'hFDF5F0
};

// Classic inputs are {level, OE_N}. Either high-impedance pair is half level.
function automatic integer dac_level(input [1:0] pair);
    dac_level = pair[0] ? 1 : (pair[1] ? 2 : 0);
endfunction

// README Display and 7fceeb6b: ink n maps to round(255*n/26).
// Amber keeps three quarters of that intensity, rounded up, in green.
function automatic [23:0] classic_pixel(input integer ink, input [2:0] option_n);
    reg [7:0] y;
    begin
        y=8'((255*ink+13)/26);
        case(option_n)
            0: classic_pixel=GA_RGB[ink];
            1: classic_pixel=ASIC_RGB[ink];
            2: classic_pixel={8'd0,y,8'd0};
            3: classic_pixel={y,8'((3*int'(y)+3)/4),8'd0};
            4: classic_pixel={8'd0,y,y};
            5: classic_pixel={y,y,y};
            default: classic_pixel=24'd0; // unused options 6 and 7
        endcase
    end
endfunction

// Arithmetic specification: native nibbles expand by 17; monitor luma is
// floor((59 R + 177 G + 20 B)/256). Amber green is Y-floor(sum/1024).
// This independent integer oracle checks the real production converter.
function automatic [23:0] native_pixel(input integer rr,gg,bb,option_n);
    integer red,green,blue,sum,y;
    begin
        red=rr*17; green=gg*17; blue=bb*17;
        sum=59*red+177*green+20*blue; y=sum/256;
        case(option_n)
            2: begin red=0; green=y; blue=0; end
            3: begin red=y; green=y-sum/1024; blue=0; end
            4: begin red=0; green=y; blue=y; end
            5: begin red=y; green=y; blue=y; end
            default: begin end
        endcase
        native_pixel={8'(red),8'(green),8'(blue)};
    end
endfunction
reg checking=0;
integer errors=0, classic_errors=0, metadata_errors=0, cadence_errors=0;
integer checks=0, count=0, ce_count=0, last_ce=-1;
integer expected_period=4;
reg [23:0] p0=0,p1=0,p2=0;
reg [3:0] m0=0,m1=0,m2=0;
bit [26:0] inks_seen [0:7];
reg pre_ce;
task automatic require_equal(input bit condition,input string what);
    if(!condition) begin
        if(errors<8) $display("FAIL %s plus=%0d hq=%0d fs=%0d mode=%0d mix=%0d gamma=%0d cycle=%0d rgb=%h expected=%h out_rgb=%h expected_out=%h meta=%h expected_meta=%h",
            what,plus,hq,fs,mode,mix,gamma_en,count,rgb,p0,out_rgb,p2,out_meta,m2);
        errors++;
        if(!plus) classic_errors++;
        if(what=="metadata latency/hold") metadata_errors++;
        if(what=="pixel-enable cadence") cadence_errors++;
    end
endtask
// Compute expected tuples from inputs before the clock, never from DUT RGB.
always @(posedge clk) begin
    pre_ce=ce;
    if(checking) begin
        count++;
        if(pre_ce) begin
            if(last_ce>=0) require_equal(count-last_ce==expected_period,"pixel-enable cadence");
            last_ce=count; ce_count++;
            p2=gamma_en ? ~p1 : p1; m2=m1;
            p1=p0; m1=m0;
            m0=meta;
            // Blank before gamma so the inverting curve maps black to white.
            if(tag) p0=24'd0;
            else if(plus) p0=native_pixel(int'(r),int'(g),int'(b),int'(mix));
            else begin
                integer ink;
                ink=9*dac_level(g[1:0])+3*dac_level(r[1:0])+dac_level(b[1:0]);
                p0=classic_pixel(ink,mix);
                if(ce_count>4) inks_seen[mix][ink]=1;
            end
        end
        #1;
        if(ce_count>4) begin
            checks++;
            require_equal(converted_meta==m0 && out_meta==m2,"metadata latency/hold");
            require_equal(rgb==p0,"conversion latency/hold");
            require_equal(out_rgb==p2,"gamma pixel identity");
        end
    end
end
integer tick_n=0;
task automatic tick(input bit frame_sync);
    @(negedge clk);
    ce16=(tick_n%4==0);
    // Changes during disabled clocks catch accidental ungated sampling too.
    r=4'(tick_n*7+tick_n/4+1); g=4'(tick_n*3+tick_n/7+2); b=4'(tick_n*11+tick_n/13+5);
    // GA40010/video.sv only emits 00_00_01 for ink 1. Avoid the synthetic
    // 00_00_11 combination, which has no upstream palette entry.
    if(!plus && {r[1:0],g[1:0],b[1:0]}==6'b00_00_11) b[1]=0;
    // Period 5 shares no factor with any enabled-pixel period (4/8/16), so a
    // tag that lands one enabled edge early or late cannot stay hidden.
    tag=mask_drive & 1'(tick_n/5);
    meta={1'(tick_n/17), (frame_sync | (checking && !hq && !fs && tick_n%131<17)),
        1'(tick_n/23),1'(tick_n/37)};
    tick_n++;
endtask
initial begin
    // Inverting every channel makes enabled-gamma checks distinguish bypass.
    for(integer i=0;i<768;i++) begin
        @(negedge clk); gamma_wr=1; gamma_addr=10'(i); gamma_value=8'(255-(i%256));
    end
    @(negedge clk); gamma_wr=0;
    for(integer route=0;route<3;route++) begin
        hq=(route==1); fs=(route==2);
        for(integer md=0;md<4;md++) begin
            mode=2'(md);
            // Acquire highest frame mode through the actual production state
            // machine. Two frame boundaries transfer mode_next to mode_fs.
            repeat(3) begin
                repeat(256) tick(0);
                repeat(16) tick(1);
            end
            expected_period=(route==0) ? 4 : ((md==2) ? 4 : ((md==1) ? 8 : 16));
            for(integer machine=0;machine<2;machine++) begin
                plus=1'(machine);
                for(integer option_n=0;option_n<8;option_n++) begin
                    mix=3'(option_n);
                    // One colour option per machine/route/mode carries the
                    // B6 mask; the other seven keep the unmasked contract as
                    // the compatibility control.
                    mask_drive=(option_n==0);
                    for(integer gamma_mode=0;gamma_mode<2;gamma_mode++) begin
                        gamma_en=1'(gamma_mode);
                        count=0;ce_count=0;last_ce=-1;checking=1;
                        repeat(512) tick(0);
                        @(negedge clk); checking=0;
                    end
                end
            end
            $display("checked route=%0d mode=%0d period=%0d",route,md,expected_period);
        end
    end
    for(integer option_n=0;option_n<8;option_n++)
        if(!(&inks_seen[option_n]))
            $fatal(1,"missing unmasked classic inks mix=%0d missing=%h",option_n,~inks_seen[option_n]);
    $display("B8-6 checks=%0d errors=%0d",checks,errors);
    $display("classic_errors=%0d metadata_errors=%0d cadence_errors=%0d",classic_errors,metadata_errors,cadence_errors);
    if(errors!=0) $fatal(1,"video colour boundary contract violated");
    $finish;
end
endmodule
