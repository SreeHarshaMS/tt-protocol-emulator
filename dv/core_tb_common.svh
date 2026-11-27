// Shared harness for the firmware testbenches: emu_core, pull-up pads, 100 MHz clock,
// program loading and the host side of the FIFOs. `include it inside the testbench module
// after `import emu_isa_pkg::*; import emu_fw_pkg::*;`.
  logic        clk = 0, rst_n = 0, run = 0;
  logic        prog_we = 0;
  logic [6:0]  prog_addr = 0;
  logic [15:0] prog_data = 0;
  logic        tx_wr = 0;
  logic [7:0]  tx_wdata = 0;
  logic        tx_full, rx_rd = 0, rx_empty, halted;
  logic [7:0]  rx_rdata, pin_out, pin_oe;
  logic [7:0]  got [$];
  int          errors = 0;

  tri1 [7:0] pad;                       // every pad has a pull-up, like an open-drain bus
  genvar g;
  generate
    for (g = 0; g < 8; g++) begin : g_pad
      assign pad[g] = pin_oe[g] ? pin_out[g] : 1'bz;
    end
  endgenerate

  emu_core dut (
    .clk(clk), .rst_n(rst_n), .run(run),
    .prog_we(prog_we), .prog_addr(prog_addr), .prog_data(prog_data),
    .tx_wr(tx_wr), .tx_wdata(tx_wdata), .tx_full(tx_full),
    .rx_rd(rx_rd), .rx_rdata(rx_rdata), .rx_empty(rx_empty),
    .pin_in(pad), .pin_out(pin_out), .pin_oe(pin_oe), .halted(halted));

  always #5 clk = ~clk;

  // host: drain the RX FIFO into got[]
  always @(posedge clk) begin
    rx_rd <= 1'b0;
    if (run && !rx_empty && !rx_rd) begin
      got.push_back(rx_rdata);
      rx_rd <= 1'b1;
    end
  end

  task automatic load_and_run(input prog_t p, input int n);
    if (n > 64) begin errors++; $display("FAIL: program is %0d words", n); end
    repeat (4) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);
    for (int i = 0; i < 64; i++) begin
      @(posedge clk);
      prog_we <= 1'b1; prog_addr <= i[6:0]; prog_data <= p[i];
    end
    @(posedge clk);
    prog_we <= 1'b0;
    run <= 1'b1;
  endtask

  task automatic push(input logic [7:0] b);
    do @(posedge clk); while (tx_full);
    tx_wr <= 1'b1; tx_wdata <= b;
    @(posedge clk);
    tx_wr <= 1'b0;
  endtask

  task automatic pop(output logic [7:0] b);
    while (got.size() == 0) @(posedge clk);
    b = got.pop_front();
  endtask

  task automatic check(input string what, input logic [31:0] act, input logic [31:0] exp);
    if (act !== exp) begin
      errors++;
      $display("FAIL: %s = %h, expected %h", what, act, exp);
    end else $display("ok  : %s = %h", what, act);
  endtask
