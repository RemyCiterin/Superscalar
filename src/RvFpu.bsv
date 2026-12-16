import SpecialFIFOs::*;
import RvInstr :: *;
import Vector :: *;
import RvExec :: *;
import RvAlu :: *;
import Fifo :: *;
import FIFOF::*;

import FMA::*;

import SquareRoot :: *;
import FloatingPoint::*;
import Divide::*;

import Connectable :: *;
import ClientServer::*;
import GetPut::*;

import "BDPI" function Action print_float(Float x);

(* synthesize *)
module mkFpu(ExecIfc#(0));
  FIFOF#(AluRequest) stage1 <- mkLFIFOF;
  Reg#(Bool) pipelined1 <- mkRegU;
  Reg#(Bool) fma1 <- mkRegU;

  FIFOF#(AluRequest) stage2 <- mkLFIFOF;
  Reg#(Bool) pipelined2 <- mkRegU;
  Reg#(Bool) fma2 <- mkRegU;

  FIFOF#(AluResponse) stage3 <- mkLFIFOF;
  Reg#(Bool) pipelined3 <- mkRegU;
  Reg#(Bool) fma3 <- mkRegU;

  let divider <- mkFloatDivider;
  let sqrt <- mkFloatSqrt;

  let fma <- mkFMA;

  method Bool canEnter = stage1.notFull && fma.canPut;
  method Action enter(AluRequest req, Bool rdy1, Bool rdy2);
    RoundMode round = getRoundMode(req.frm);
    Float rs1 = unpack(req.rs1);
    Float rs2 = unpack(req.rs2);
    Float rs3 = unpack(req.rs3);
    Bool pipelined = True;

    if (False) begin
      $write("op: 0x%h ", req.pc, fshow(req.instr.opcode), " ");
      if (req.instr.rs1.float) print_float(rs1); else $write("%0x",req.rs1); $write(" ");
      if (req.instr.rs2.float) print_float(rs2); else $write("%0x",req.rs2); $write(" ");
      if (req.instr.rs3.float) print_float(rs3); else $write("%0x",req.rs3); $write(" ");
      $display;
    end

    Bool toFma =
      req.instr.opcode == Fadd_s || req.instr.opcode == Fsub_s || req.instr.opcode == Fmul_s ||
      req.instr.opcode == Fnmadd_s || req.instr.opcode == Fnmsub_s ||
      req.instr.opcode == Fmadd_s || req.instr.opcode == Fmsub_s;

    case (req.instr.opcode) matches
      Fadd_s : fma.put(tuple4(Valid(rs1), rs2, 1, round));
      Fsub_s : fma.put(tuple4(Valid(rs1), negate(rs2), 1, round));
      Fmul_s : fma.put(tuple4(Invalid, rs1, rs2, round));
      Fdiv_s : divider.request.put(tuple3(rs1, rs2, round));
      Fsqrt_s : sqrt.request.put(tuple2(rs1, round));

      Fmadd_s : fma.put(tuple4(Valid(rs3), rs1, rs2, round));
      Fmsub_s : fma.put(tuple4(Valid(negate(rs3)), rs1, rs2, round));
      Fnmadd_s : fma.put(tuple4(Valid(negate(rs3)), negate(rs1), rs2, round));
      Fnmsub_s : fma.put(tuple4(Valid(rs3), negate(rs1), rs2, round));
      default : pipelined = False;
    endcase

    pipelined1 <= pipelined;
    stage1.enq(req);
    fma1 <= toFma;
  endmethod

  interface ExecStage1 exec1;
    method forward = Invalid;
    method Action wakeupRs1(Bit#(32) _) = noAction;
    method Action wakeupRs2(Bit#(32) _) = noAction;
    method Bool valid = stage1.notEmpty && stage2.notFull;

    method Action deq;
      pipelined2 <= pipelined1;
      stage2.enq(stage1.first);
      fma2 <= fma1;
      stage1.deq;
    endmethod
  endinterface

  interface ExecStage2 exec2;
    method Maybe#(Bit#(32)) forward = Invalid;
    method Maybe#(Bit#(5)) fflags = Invalid;

    method nextPc = stage2.notEmpty ? stage2.first.pc+4 : ?;
    method Bool valid = stage2.notEmpty && stage3.notFull;
    method CauseException cause = ?;
    method Bool flush = False;
    method exception = False;

    method Action deq(Bool keep) if (!fma2 || fma.valid);
      AluResponse response = fpuCombinational(stage2.first);
      let op = stage2.first.instr.opcode;

      if (pipelined2) begin
        Tuple2#(Float, Exception) ret = ?;

        case (op) matches
          Fdiv_s   : ret <- divider.response.get;
          Fsqrt_s  : ret <- sqrt.response.get;
        endcase

        if (fma2) begin
          ret = tuple2(fma.result, fma.exn);
          fma.deq;
        end

        response.rd = pack(ret.fst);
        response.fflags = Valid(getFlags(ret.snd));
      end

      if (False) begin
        if (stage2.first.instr.rd.float) print_float(unpack((response.rd)));
        else $write("%0x",response.rd); $display;
      end

      //if (response.fflags matches tagged Valid .x &&& (x&'b11110) != 0) begin
      //  $display("ERROR 0b%b", x);
      //  $finish;
      //end

      if (keep) stage3.enq(response);
      pipelined3 <= pipelined2;
      fma3 <= fma2;
      stage2.deq;
    endmethod
  endinterface

  interface ExecStage3 exec3;
    method result = stage3.notEmpty ? stage3.first.rd : ?;
    method valid = stage3.notEmpty;

    method Action deq;
      stage3.deq;
    endmethod
  endinterface
endmodule


Bit#(32) canonicalNaN = 32'h7fc00000;

// Compute the flags to be written in the RISC-V fflags register
function Bit#(5) getFlags(FloatingPoint::Exception exn);
  Bit#(1) nv  = exn.invalid_op ? 1 : 0 ;
  Bit#(1) dz  = exn.divide_0   ? 1 : 0 ;
  Bit#(1) of  = exn.overflow   ? 1 : 0 ;
  Bit#(1) uf  = exn.underflow  ? 1 : 0 ;
  Bit#(1) nx  = exn.inexact    ? 1 : 0 ;
  return pack ({nv, dz, of, uf, nx});
endfunction

// Get the rounding mode associated with the `frm` RISC-V register
function RoundMode getRoundMode(Bit#(3) frm);
  return case (frm)
    0 : Rnd_Nearest_Even;
    1 : Rnd_Zero;
    2 : Rnd_Minus_Inf;
    3 : Rnd_Plus_Inf;
    4 : Rnd_Nearest_Away_Zero;
    default : Rnd_Nearest_Even;
  endcase;
endfunction

(* synthesize *)
module mkFloatDivider(Server#(Tuple3#(Float, Float, RoundMode), Tuple2#(Float, Exception)));
  Server#(Tuple2#(UInt#(56), UInt#(28)), Tuple2#(UInt#(28), UInt#(28)))
    divider <- mkNonPipelinedDivider(2);
  Server#(Tuple3#(Float, Float, RoundMode), Tuple2#(Float, Exception))
    fp_divider <- mkFloatingPointDivider(divider);
  return fp_divider;
endmodule

(* synthesize *)
module mkFloatSqrt(Server#(Tuple2#(Float, RoundMode), Tuple2#(Float, Exception)));
  Server#(UInt#(60), Tuple2#(UInt#(60), Bool))
    sqrt <- mkNonPipelinedSquareRooter(2);
  Server#(Tuple2#(Float, RoundMode), Tuple2#(Float, Exception))
    fp_sqrt <- mkFloatingPointSquareRooter(sqrt);
  return fp_sqrt;
endmodule

///////////////////////////////////////////////////////////////////////////////////////////////////
/// Handle the "combinational" part of the FPU, meaning all the operations we can compute
/// efficiently in one cycle like:
///
///  Fle_s,    // rd = rs1 <= rs2 ? 1 : 0
///  Flt_s,    // rd = rs1 < rs2 ? 1 : 0
///  Feq_s,    // rd = rs1 == rs2 ? 1 : 0
///  Fmin_s,   // rd = min(rs1, rs2)
///  Fmax_s,   // rd = max(rs1, rs2)
///  Fsgnj_s,  // rd = abs(rs1) * sign(rs2)
///  Fsgnjn_s, // rd = abs(rs1) * -sign(rs2)
///  Fsgnjx_s, // rd = rs1 * sign(rs2)
///  Fcvt_w_s, // rd = (int32_t) rs1
///  Fcvt_wu_s,// rd = (uint32_t) rs1
///  Fcvt_s_w, // rd = (float) rs1
///  Fcvt_s_wu,// rd = (float) rs1
///  Fclass_s, // rd = class(rs1)
///  Fmv_x_w,  // rd = *((int*)&rs1)
///  Fmv_w_x,  // rd = *((float*)&rs1)
///////////////////////////////////////////////////////////////////////////////////////////////////
function AluResponse fpuCombinational(AluRequest req);
  Exception exn = defaultValue;
  Float rs1 = unpack(req.rs1);
  Float rs2 = unpack(req.rs2);
  Bit#(32) rd = ?;

  let cmp = compareFP(rs1, rs2);

  rd = case (req.instr.opcode) matches
    Fsgnj_s : pack(Float{sign: rs2.sign, exp: rs1.exp, sfd: rs1.sfd});
    Fsgnjn_s : pack(Float{sign: !rs2.sign, exp: rs1.exp, sfd: rs1.sfd});
    Fsgnjx_s : pack(Float{sign: rs1.sign != rs2.sign, exp: rs1.exp, sfd: rs1.sfd});
    Fle_s : ( (cmp == LT || cmp == EQ) ? 1 : 0 );
    Flt_s : ( cmp == LT ? 1 : 0 );
    Feq_s : ( cmp == EQ ? 1 : 0 );
    Fmv_x_w : req.rs1;
    Fmv_w_x : req.rs1;
    default : rd;
  endcase;

  if (req.instr.opcode == Fclass_s) begin
    rd = 1;
    if (isNaN(rs1)) rd = isQNaN(rs1) ? rd << 9 : rd << 8;
    else if (isInfinity(rs1)) rd = rs1.sign ? rd : rd << 7;
    else if (isZero(rs1)) rd = rs1.sign ? rd << 3 : rd << 4;
    else if (isSubNormal(rs1)) rd = rs1.sign ? rd << 2 : rd << 5;
    else rd = rs1.sign ? rd << 1 : rd << 6;
  end

  if (req.instr.opcode == Fmin_s) begin
    rd = cmp == LT ? req.rs1 : req.rs2;
    if (isSNaN(rs1) && isSNaN(rs2)) rd = canonicalNaN;
    else if (isSNaN(rs1)) rd = req.rs2;
    else if (isSNaN(rs2)) rd = req.rs1;

    else if (isQNaN(rs1) && isQNaN(rs2)) rd = canonicalNaN;
    else if (isQNaN(rs1)) rd = req.rs2;
    else if (isQNaN(rs2)) rd = req.rs1;

    else if (isZero(rs1) && !rs1.sign && isZero(rs2) && rs2.sign) rd = req.rs2;
    else if (isZero(rs1) && rs1.sign && isZero(rs2) && !rs2.sign) rd = req.rs1;
    if (isSNaN(rs1) || isSNaN(rs2)) exn.invalid_op = True;
  end

  if (req.instr.opcode == Fmax_s) begin
    rd = cmp == LT ? req.rs2 : req.rs1;
    if (isSNaN(rs1) && isSNaN(rs2)) rd = canonicalNaN;
    else if (isSNaN(rs1)) rd = req.rs2;
    else if (isSNaN(rs2)) rd = req.rs1;

    else if (isQNaN(rs1) && isQNaN(rs2)) rd = canonicalNaN;
    else if (isQNaN(rs1)) rd = req.rs2;
    else if (isQNaN(rs2)) rd = req.rs1;

    else if (isZero(rs1) && !rs1.sign && isZero(rs2) && rs2.sign) rd = req.rs1;
    else if (isZero(rs1) && rs1.sign && isZero(rs2) && !rs2.sign) rd = req.rs2;
    if (isSNaN(rs1) || isSNaN(rs2)) exn.invalid_op = True;
  end

  if (req.instr.opcode == Flt_s || req.instr.opcode == Feq_s || req.instr.opcode == Fle_s) begin
    if (isSNaN(rs1) || isSNaN(rs2)) rd = 0;
    else if (isQNaN(rs1) || isQNaN(rs2)) rd = 0;
    if (isSNaN(rs1) || isSNaN(rs2)) exn.invalid_op = True;
  end

  if (req.instr.opcode == Fcvt_s_w) begin
    let result =
      Tuple2#(Float, Exception)'(
        vFixedToFloat(Int#(32)'(unpack(req.rs1)), 6'd0, getRoundMode(req.frm))
      );
    rd = pack(result.fst);
    exn = result.snd;
  end

  if (req.instr.opcode == Fcvt_s_wu) begin
    let result =
      Tuple2#(Float, Exception)'(
        vFixedToFloat(UInt#(32)'(unpack(req.rs1)), 6'd0, getRoundMode(req.frm))
      );
    rd = pack(result.fst);
    exn = result.snd;
  end

  if (req.instr.opcode == Fcvt_w_s) begin
    let result = Tuple2#(Int#(32), Exception)'(vFloatToFixed(6'd0, rs1, getRoundMode(req.frm)));
    rd = pack(result.fst);
    exn = result.snd;
  end

  if (req.instr.opcode == Fcvt_wu_s) begin
    let arg = Float{sfd: rs1.sfd, exp: rs1.exp, sign: False};
    let result = Tuple2#(UInt#(32), Exception)'(vFloatToFixed(6'd0, arg, getRoundMode(req.frm)));

    if (rs1.sign) begin
      rd = 0;
      if (pack(exn) != 0) exn.invalid_op = True;
    end else if (isInfinity(rs1)) begin
      rd = 32'hffffffff;
    end else if (isNaN(rs1)) begin
      rd = 32'hffffffff;
    end
  end

  return AluResponse {
    fflags: Valid(getFlags(exn)),
    exception: False,
    forward: Invalid,
    flush: False,
    pc: req.pc+4,
    cause: ?,
    tval: ?,
    rd: rd
  };
endfunction

