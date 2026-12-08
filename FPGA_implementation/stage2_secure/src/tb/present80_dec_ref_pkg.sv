//======================================================================
// present80_dec_ref_pkg.sv - behavioral PRESENT-80 decryption + decryption key
//   present80_deckey(key)          : key-schedule state after 31 updates (kappa_32)
//   present80_dec_ref(ct, key)     : decryption with the MASTER key, as in the paper
//   (independent of the RTL: round keys are expanded forward, used in reverse)
//======================================================================
package present80_dec_ref_pkg;

  localparam logic [3:0] SB  [16] = '{4'hC, 4'h5, 4'h6, 4'hB, 4'h9, 4'h0, 4'hA, 4'hD,
                                      4'h3, 4'hE, 4'hF, 4'h8, 4'h4, 4'h7, 4'h1, 4'h2};

  function automatic logic [79:0] present80_deckey(input logic [79:0] key);
    logic [79:0] k;
    k = key;
    for (int r = 1; r <= 31; r++) begin
      k = {k[18:0], k[79:19]};
      k[79:76] = SB[k[79:76]];
      k[19:15] = k[19:15] ^ 5'(r);
    end
    return k;
  endfunction

  function automatic logic [63:0] present80_dec_ref(input logic [63:0] ct,
                                                    input logic [79:0] key);
    logic [63:0] rk [1:32];
    logic [3:0]  sbinv [16];
    logic [79:0] k;
    logic [63:0] s, t;
    for (int i = 0; i < 16; i++) sbinv[SB[i]] = 4'(i);
    k = key;
    for (int r = 1; r <= 32; r++) begin
      rk[r] = k[79:16];
      k = {k[18:0], k[79:19]};
      k[79:76] = SB[k[79:76]];
      k[19:15] = k[19:15] ^ 5'(r);
    end
    s = ct ^ rk[32];
    for (int r = 31; r >= 1; r--) begin
      for (int i = 0; i < 64; i++) t[i] = s[(i == 63) ? 63 : (16*i) % 63];  // inverse pLayer
      for (int i = 0; i < 16; i++) s[4*i +: 4] = sbinv[t[4*i +: 4]];        // inverse sBoxLayer
      s = s ^ rk[r];
    end
    return s;
  endfunction

endpackage
