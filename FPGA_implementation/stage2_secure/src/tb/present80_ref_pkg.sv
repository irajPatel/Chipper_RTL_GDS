//======================================================================
// present80_ref_pkg.sv - verification package shared by both testbenches
//   * present80_ref(): behavioral PRESENT-80, written as in the paper
//   * KAT: known-answer vectors
//======================================================================
package present80_ref_pkg;

  localparam logic [3:0] SBOX [16] = '{4'hC, 4'h5, 4'h6, 4'hB, 4'h9, 4'h0, 4'hA, 4'hD,
                                       4'h3, 4'hE, 4'hF, 4'h8, 4'h4, 4'h7, 4'h1, 4'h2};

  function automatic logic [63:0] present80_ref(input logic [63:0] pt,
                                                input logic [79:0] key);
    logic [63:0] s, t;
    logic [79:0] k;
    s = pt;
    k = key;
    for (int r = 1; r <= 31; r++) begin
      s = s ^ k[79:16];                                              // addRoundKey
      for (int i = 0; i < 16; i++) t[4*i +: 4] = SBOX[s[4*i +: 4]];   // sBoxLayer
      for (int i = 0; i < 64; i++) s[(i == 63) ? 63 : (16*i) % 63] = t[i]; // pLayer
      k = {k[18:0], k[79:19]};                                       // key update
      k[79:76] = SBOX[k[79:76]];
      k[19:15] = k[19:15] ^ 5'(r);
    end
    return s ^ k[79:16];
  endfunction

  typedef struct { logic [63:0] pt; logic [79:0] key; logic [63:0] ct; } kat_t;

  localparam int N_KAT = 29;
  localparam kat_t KAT [N_KAT] = '{
    // official PRESENT-80 vectors (Bogdanov et al., CHES 2007)
    '{64'h0000000000000000, 80'h00000000000000000000, 64'h5579c1387b228445},
    '{64'h0000000000000000, 80'hffffffffffffffffffff, 64'he72c46c0f5945049},
    '{64'hffffffffffffffff, 80'h00000000000000000000, 64'ha112ffc72f68417b},
    '{64'hffffffffffffffff, 80'hffffffffffffffffffff, 64'h3333dcd3213210d2},
    // paper vector from Abhirajan-R/fpga-present-reimplementation
    '{64'h0000000000003b1e, 80'h000000000000050ba282, 64'h21eb3cf6625a7db3},
    // vectors from the verified saiedhk/PresentCryptoEngine simulation
    '{64'h834349fd8e99a23b, 80'h00000000000000000000, 64'hcb69cb8566e0b8ac},
    '{64'h9281dcb8a883a38c, 80'h00000000000000000000, 64'h7630f7fc676a0452},
    '{64'hd392f4ec58356aeb, 80'h00000000000000000000, 64'h593e2847377c2077},
    '{64'h3e5380018fc28d70, 80'h00000000000000000000, 64'h8a078c964bd54d3a},
    '{64'h0000000000000000, 80'h3014f4d8c37d9cc7e689, 64'hfdc84ac3b81a9d6f},
    '{64'h834349fd8e99a23b, 80'h3014f4d8c37d9cc7e689, 64'h19fb2bde5b700ddf},
    '{64'h9281dcb8a883a38c, 80'h3014f4d8c37d9cc7e689, 64'h3a21b91c91c0c6d4},
    '{64'hd392f4ec58356aeb, 80'h3014f4d8c37d9cc7e689, 64'h2853fe9153cb1cce},
    '{64'h3e5380018fc28d70, 80'h3014f4d8c37d9cc7e689, 64'h0b506bedef0036f2},
    '{64'h0000000000000000, 80'h88239f8276ec927c8dec, 64'h0985f39458efba2d},
    '{64'h834349fd8e99a23b, 80'h88239f8276ec927c8dec, 64'hddba34e868984341},
    '{64'h9281dcb8a883a38c, 80'h88239f8276ec927c8dec, 64'ha23eb5fab47aa381},
    '{64'hd392f4ec58356aeb, 80'h88239f8276ec927c8dec, 64'hf362a13cfa39624a},
    '{64'h3e5380018fc28d70, 80'h88239f8276ec927c8dec, 64'h7402b2f404e2d66e},
    '{64'h0000000000000000, 80'h610dcecce9a001117102, 64'hd4298d5f1b34202e},
    '{64'h834349fd8e99a23b, 80'h610dcecce9a001117102, 64'hd8f5e23f1773e6c5},
    '{64'h9281dcb8a883a38c, 80'h610dcecce9a001117102, 64'h65127162b05b7a01},
    '{64'hd392f4ec58356aeb, 80'h610dcecce9a001117102, 64'h05a4c664606b6151},
    '{64'h3e5380018fc28d70, 80'h610dcecce9a001117102, 64'h1a80c3315cc93d19},
    '{64'h0000000000000000, 80'h01f43bbc9b2001545339, 64'hc0c79d5fbcf1a7c0},
    '{64'h834349fd8e99a23b, 80'h01f43bbc9b2001545339, 64'h9c04c5b00e6c65c4},
    '{64'h9281dcb8a883a38c, 80'h01f43bbc9b2001545339, 64'h7bae47066836b14e},
    '{64'hd392f4ec58356aeb, 80'h01f43bbc9b2001545339, 64'h0fe6eef3d6b17ac2},
    '{64'h3e5380018fc28d70, 80'h01f43bbc9b2001545339, 64'hbc39696057608cfa}
  };

endpackage
