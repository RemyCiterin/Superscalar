////////////////////////////////////////////////////////////////////////////////
//  Filename    : FloatUtils.bsv
//  Description  : Re-implement the FMA in FloatingPoint.bsv
//                   with extra configuration for timings/pipelining
////////////////////////////////////////////////////////////////////////////////

import FloatingPoint :: *;
import FloatUtils::*;
import ClientServer :: *;
import SpecialFIFOs :: *;
import StmtFSM :: *;
import GetPut :: *;
import BUtils::*;
import FIFOF::*;
import FIFO::*;

typedef Tuple4#(
    Maybe#(FloatingPoint#(e,m)),
    FloatingPoint#(e,m),
    FloatingPoint#(e,m),
    RoundMode
  ) FMA_Stage0#(numeric type e, numeric type m);

typedef Tuple7#(
    CommonState#(e,m),
    Bool,
    FloatingPoint#(e,m),
    Bool,
    Int#(ebits),
    Bit#(mbits),
    Bit#(mbits)
  ) FMA_Stage1#(numeric type e, numeric type m, numeric type ebits, numeric type mbits);

typedef Tuple6#(
    CommonState#(e,m),
    Bool,
    FloatingPoint#(e,m),
    Bool,
    Int#(ebits),
    Bit#(mmbits)
  ) FMA_Stage2#(numeric type e, numeric type m, numeric type ebits, numeric type mmbits);

typedef Tuple5#(
    CommonState#(e,m),
    Bool,
    FloatingPoint#(e,m),
    FloatingPoint#(e,m),
    Bit#(2)
  ) FMA_Stage3#(numeric type e, numeric type m);

typedef Tuple8#(
    CommonState#(e,m),
    Bool,
    Bool,
    Bool,
    Int#(ebits),
    Int#(ebits),
    Bit#(m5bits),
    Bit#(m5bits)
  ) FMA_Stage4#(numeric type e, numeric type m, numeric type ebits, numeric type m5bits);

typedef Tuple7#(
    CommonState#(e,m),
    Bool,
    Bool,
    Bool,
    Int#(ebits),
    Bit#(m5bits),
    Bit#(m5bits)
  ) FMA_Stage5#(numeric type e, numeric type m, numeric type ebits, numeric type m5bits);

typedef Tuple7#(
    CommonState#(e,m),
    Bool,
    Bool,
    Bool,
    Int#(ebits),
    Bit#(m5bits),
    Bit#(m5bits)
  ) FMA_Stage6#(numeric type e, numeric type m, numeric type ebits, numeric type m5bits);

typedef Tuple5#(
    CommonState#(e,m),
    Bool,
    FloatingPoint#(e,m),
    Bit#(2),
    Bool
  ) FMA_Stage7#(numeric type e, numeric type m);

typedef Tuple2#(FloatingPoint#(e,m),Exception) FMA_Stage8#(numeric type e, numeric type m);

`define FMA_PROVISOS \
      Add#(e,2,ebits), \
      Add#(m,1,mbits), \
      Add#(m,5,m5bits), \
      Add#(mbits,mbits,mmbits), \
      Add#(1, a__, mmbits), \
      Add#(m, b__, mmbits), \
      Add#(c__, TLog#(TAdd#(1, mmbits)), TAdd#(e, 1)), \
      Add#(d__, TLog#(TAdd#(1, m5bits)), TAdd#(e, 1)), \
      Add#(1, TAdd#(1, TAdd#(m, 3)), m5bits)

function FMA_Stage1#(e,m,ebits,mbits) fma_stage1(FMA_Stage0#(e,m) in) provisos(`FMA_PROVISOS);
  match { .mopA, .opB, .opC, .rmode } = in;
  CommonState#(e,m) s = CommonState {
    res: tagged Invalid,
    exc: defaultValue,
    rmode: rmode
  };

  Bool acc = False;
  FloatingPoint#(e,m) opA = 0;

  if (mopA matches tagged Valid .opA_) begin
    opA = opA_;
    acc = True;
  end

  Int#(ebits) expB = isSubNormal(opB) ? fromInteger(minexp(opB)) : signExtend(unpack(unbias(opB)));
  Int#(ebits) expC = isSubNormal(opC) ? fromInteger(minexp(opC)) : signExtend(unpack(unbias(opC)));

  Bit#(mbits) sfdB = { getHiddenBit(opB), opB.sfd };
  Bit#(mbits) sfdC = { getHiddenBit(opC), opC.sfd };

  Bool sgnBC = opB.sign != opC.sign;
  Bool infBC = isInfinity(opB) || isInfinity(opC);
  Bool zeroBC = isZero(opB) || isZero(opC);
  Int#(ebits) expBC = expB + expC;

  if (isSNaN(opA)) begin
    s.res = tagged Valid nanQuiet(opA);
    s.exc.invalid_op = True;
  end else if (isSNaN(opB)) begin
    s.res = tagged Valid nanQuiet(opB);
    s.exc.invalid_op = True;
  end else if (isSNaN(opC)) begin
    s.res = tagged Valid nanQuiet(opC);
    s.exc.invalid_op = True;
  end else if (isQNaN(opA)) begin
    s.res = tagged Valid opA;
  end else if (isQNaN(opB)) begin
    s.res = tagged Valid opB;
  end else if (isQNaN(opC)) begin
    s.res = tagged Valid opC;
  end else if (
    (isInfinity(opB) && isZero(opC)) || (isZero(opB) && isInfinity(opC)) ||
    (isInfinity(opA) && infBC && (opA.sign != sgnBC))) begin
    // product of zero and infinity or addition of opposite sign infinity
    s.res = tagged Valid qnan();
    s.exc.invalid_op = True;
  end else if (isInfinity(opA)) begin
    s.res = tagged Valid opA;
  end else if (infBC) begin
    s.res = tagged Valid infinity(sgnBC);
  end  else if (isZero(opA) && zeroBC && (opA.sign == sgnBC)) begin
    s.res = tagged Valid opA;
  end

  return tuple7(s, acc, opA, sgnBC, expBC, sfdB, sfdC);
endfunction

function FMA_Stage2#(e,m,ebits,mmbits) fma_stage2(FMA_Stage1#(e,m,ebits,mbits) in)
  provisos(`FMA_PROVISOS);
  match { .s, .acc, .opA, .sgnBC, .expBC, .sfdB, .sfdC } = in;

  let sfdBC = primMul(sfdB, sfdC);

  return tuple6(s, acc, opA, sgnBC, expBC, sfdBC);
endfunction

function FMA_Stage3#(e,m) fma_stage3(FMA_Stage2#(e,m,ebits,mmbits) in) provisos(`FMA_PROVISOS);
  match { .s, .acc, .opA, .sgnBC, .expBC, .sfdBC } = in;

  FloatingPoint#(e,m) bc = defaultValue;
  Bit#(2) guardBC = ?;

  if (s.res matches tagged Invalid) begin
    if (expBC > fromInteger(maxexp(bc))) begin
      bc.sign = sgnBC;
      bc.exp = maxBound - 1;
      bc.sfd = maxBound;
      guardBC = '1;

      s.exc.overflow = True;
      s.exc.inexact = True;
    end else if (expBC < (fromInteger(minexp_subnormal(bc))-2)) begin
      bc.sign = sgnBC;
      bc.exp = 0;
      bc.sfd = 0;
      guardBC = 0;

      if (|sfdBC == 1) begin
        guardBC = 1;
        s.exc.underflow = True;
        s.exc.inexact = True;
      end
    end else begin
      let shift = fromInteger(minexp(bc)) - expBC;
      if (shift > 0) begin
        // subnormal
        Bit#(1) sfdlsb = |(sfdBC << (fromInteger(valueOf(mmbits)) - shift));

        sfdBC = sfdBC >> shift;
        sfdBC[0] = sfdBC[0] | sfdlsb;

        bc.exp = 0;
      end else begin
        bc.exp = cExtend(expBC + fromInteger(bias(bc)));
      end

      bc.sign = sgnBC;
      let y = normalize(bc, sfdBC);
      bc = tpl_1(y);
      guardBC = tpl_2(y);
      s.exc = s.exc | tpl_3(y);
    end
  end

  return tuple5(s, acc, opA, bc, guardBC);
endfunction

function FMA_Stage4#(e,m,ebits,m5bits) fma_stage4(FMA_Stage3#(e,m) in) provisos(`FMA_PROVISOS);
  match { .s, .acc, .opA, .opBC, .guardBC } = in;

  Int#(ebits) expA = isSubNormal(opA) ? fromInteger(minexp(opA)) : signExtend(unpack(unbias(opA)));
  Int#(ebits) expBC =
    isSubNormal(opBC) ? fromInteger(minexp(opBC)) : signExtend(unpack(unbias(opBC)));

  Bit#(m5bits) sfdA = {1'b0, getHiddenBit(opA), opA.sfd, 3'b0};
  Bit#(m5bits) sfdBC = {1'b0, getHiddenBit(opBC), opBC.sfd, guardBC, 1'b0};

  Bool sub = opA.sign != opBC.sign;

  Int#(ebits) exp = ?;
  Int#(ebits) shift = ?;
  Bit#(m5bits) x = ?;
  Bit#(m5bits) y = ?;
  Bool sgn = ?;

  if ((!acc) || (expBC > expA) || ((expBC == expA) && (sfdBC > sfdA))) begin
    exp = expBC;
    shift = expBC - expA;
    x = sfdBC;
    y = sfdA;
    sgn = opBC.sign;
  end else begin
    exp = expA;
    shift = expA - expBC;
    x = sfdA;
    y = sfdBC;
    sgn = opA.sign;
  end

  return tuple8(s, acc, sub, sgn, exp, shift, x, y);
endfunction

function FMA_Stage5#(e,m,ebits,m5bits) fma_stage5(FMA_Stage4#(e,m,ebits,m5bits) in)
  provisos(`FMA_PROVISOS);
  match { .s, .acc, .sub, .sgn, .exp, .shift, .x, .y } = in;

  if (s.res matches tagged Invalid) begin
    if (shift < fromInteger(valueOf(m5bits))) begin
      Bit#(m5bits) guard;

      guard = y << (fromInteger(valueOf(m5bits)) - shift);
      y = y >> shift;
      y[0] = y[0] | (|guard);
    end else if (|y == 1) begin
      y = 1;
    end
  end

  return tuple7(s, acc, sub, sgn, exp, x, y);
endfunction

function FMA_Stage6#(e,m,ebits,m5bits) fma_stage6(FMA_Stage5#(e,m,ebits,m5bits) in)
  provisos(`FMA_PROVISOS);
  match { .s, .acc, .sub, .sgn, .exp, .x, .y } = in;

  let sum = x + y;
  let diff = x - y;

  return tuple7(s, acc, sub, sgn, exp, sum, diff);
endfunction

function FMA_Stage7#(e,m) fma_stage7(FMA_Stage6#(e,m,ebits,m5bits) in) provisos(`FMA_PROVISOS);
  match { .s, .acc, .sub, .sgn, .exp, .sum, .diff } = in;

  FloatingPoint#(e,m) out = defaultValue;
  Bit#(2) guard = 0;

  if (s.res matches tagged Invalid) begin
    Bit#(m5bits) sfd;

    sfd = sub ? diff : sum;

    out.sign = sgn;
    out.exp = cExtend(exp + fromInteger(bias(out)));

    let y = normalize(out, sfd);
    out = tpl_1(y);
    guard = tpl_2(y);
    s.exc = s.exc | tpl_3(y);
  end

  return tuple5(s, acc, out, guard, sub);
endfunction

function FMA_Stage8#(e,m) fma_stage8(FMA_Stage7#(e,m) in) provisos(`FMA_PROVISOS);
  match { .s, .acc, .out, .guard, .sub } = in;

  if (s.res matches tagged Valid .x) begin
    out = x;
  end else begin
    let y = round(s.rmode, out, guard);
    out = tpl_1(y);
    s.exc = s.exc | tpl_2(y);

    // adjust sign for exact zero result
    if (acc && isZero(out) && !s.exc.inexact && sub) begin
      out.sign = (s.rmode == Rnd_Minus_Inf);
    end
  end

  return tuple2(out,s.exc);
endfunction

interface FMA#(numeric type e, numeric type m);
  (* always_ready *)
  method Bool canPut;
  method Action put
    (Tuple4#(Maybe#(FloatingPoint#(e,m)), FloatingPoint#(e,m), FloatingPoint#(e,m), RoundMode) req);

  (* always_ready *)
  method Bool valid;
  (* always_ready *)
  method Exception exn;
  (* always_ready *)
  method FloatingPoint#(e,m) result;
  method Action deq;
endinterface

////////////////////////////////////////////////////////////////////////////////
/// Floating point fused multiply accumulate
////////////////////////////////////////////////////////////////////////////////
module mkFMA(FMA#(e,m)) provisos(`FMA_PROVISOS);
  // F T T F T F F  => FMAX=33.17 MHz on ECPR-85F (yosys+nextpnr)
  // It's a local optimum: any flip from T to F in this list lose around 10MHz
  Bool enable1 = False; // check operands, compute exponent for multiply
  Bool enable2 = True; // start multiply
  Bool enable3 = True; // normalize multiplication result
  Bool enable4 = False; // calculate shift and sign for add
  Bool enable5 = True; // shift second add operand
  Bool enable6 = False; // add/subtract sfd
  Bool enable7 = False; // normalize addition result

  FIFOF#(FMA_Stage0#(e,m)) fOperand_S0 <- mkLFIFOF;
  FIFOF#(FMA_Stage1#(e,m,ebits,mbits)) fState_S1 <- mkLFIFOF;
  FIFOF#(FMA_Stage2#(e,m,ebits,mmbits)) fState_S2 <- mkLFIFOF;
  FIFOF#(FMA_Stage3#(e,m)) fState_S3 <- mkLFIFOF;
  FIFOF#(FMA_Stage4#(e,m,ebits,m5bits)) fState_S4 <- mkLFIFOF;
  FIFOF#(FMA_Stage5#(e,m,ebits,m5bits)) fState_S5 <- mkLFIFOF;
  FIFOF#(FMA_Stage6#(e,m,ebits,m5bits)) fState_S6 <- mkLFIFOF;
  FIFOF#(FMA_Stage7#(e,m)) fState_S7 <- mkLFIFOF;

  let data0 = fOperand_S0.first;
  let data1 = enable1 ? fState_S1.first : fma_stage1(data0);
  let data2 = enable2 ? fState_S2.first : fma_stage2(data1);
  let data3 = enable3 ? fState_S3.first : fma_stage3(data2);
  let data4 = enable4 ? fState_S4.first : fma_stage4(data3);
  let data5 = enable5 ? fState_S5.first : fma_stage5(data4);
  let data6 = enable6 ? fState_S6.first : fma_stage6(data5);
  let data7 = enable7 ? fState_S7.first : fma_stage7(data6);
  let data8 = fma_stage8(data7);

  let valid0 = fOperand_S0.notEmpty;
  let valid1 = enable1 ? fState_S1.notEmpty : valid0;
  let valid2 = enable2 ? fState_S2.notEmpty : valid1;
  let valid3 = enable3 ? fState_S3.notEmpty : valid2;
  let valid4 = enable4 ? fState_S4.notEmpty : valid3;
  let valid5 = enable5 ? fState_S5.notEmpty : valid4;
  let valid6 = enable6 ? fState_S6.notEmpty : valid5;
  let valid7 = enable7 ? fState_S7.notEmpty : valid6;

  let deq0 = fOperand_S0.deq;
  let deq1 = enable1 ? fState_S1.deq : deq0;
  let deq2 = enable2 ? fState_S2.deq : deq1;
  let deq3 = enable3 ? fState_S3.deq : deq2;
  let deq4 = enable4 ? fState_S4.deq : deq3;
  let deq5 = enable5 ? fState_S5.deq : deq4;
  let deq6 = enable6 ? fState_S6.deq : deq5;
  let deq7 = enable7 ? fState_S7.deq : deq6;

  // check operands, compute exponent for multiply
  if (enable1) rule s1_stage;
    fState_S1.enq(fma_stage1(data0));
    deq0;
  endrule

  // start multiply
  if (enable2) rule s2_stage;
    fState_S2.enq(fma_stage2(data1));
    deq1;
  endrule


  // normalize multiplication result
  if (enable3) rule s3_stage;
    fState_S3.enq(fma_stage3(data2));
    deq2;
  endrule


  // calculate shift and sign for add
  if (enable4) rule s4_stage;
    fState_S4.enq(fma_stage4(data3));
    deq3;
  endrule


  // shift second add operand
  if (enable5) rule s5_stage;
    fState_S5.enq(fma_stage5(data4));
    deq4;
  endrule


  // add/subtract sfd
  if (enable6) rule s6_stage;
    fState_S6.enq(fma_stage6(data5));
    deq5;
  endrule


  // normalize addition result
  if (enable7) rule s7_stage;
    fState_S7.enq(fma_stage7(data6));
    deq6;
  endrule

  method canPut = fOperand_S0.notFull;
  method put = fOperand_S0.enq;

  method valid = valid7;
  method deq = deq7;
  method result = valid7 ? data8.fst : ?;
  method exn = valid7 ? data8.snd : ?;
endmodule : mkFMA

(* synthesize *)
module mkTest(FMA#(7,21));
  let fma <- mkFMA();
  return fma;
endmodule
