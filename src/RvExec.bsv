import MultiRegFile :: *;
import RvBranchPred :: *;
import ForwardBRAM :: *;
import BuildVector :: *;
import RvDCache :: *;
import BRAMCore :: *;
import RegFile :: *;
import RvInstr :: *;
import RvFetch :: *;
import Vector :: *;
import Assert :: *;
import RvAlu :: *;
import RvCSR :: *;
import UART :: *;
import Fifo :: *;

import Connectable :: *;
import TLTypes :: *;
import TLBram :: *;

interface ExecStage1;
  (* always_ready *) method Maybe#(Bit#(32)) forward;
  (* always_ready *) method Action wakeupRs1(Bit#(32) value);
  (* always_ready *) method Action wakeupRs2(Bit#(32) value);

  (* always_ready *) method Bool valid;
  method Action deq;
endinterface

interface ExecStage2;
  (* always_ready *) method Maybe#(Bit#(32)) forward;

  (* always_ready *) method CauseException cause;
  (* always_ready *) method Maybe#(Bit#(5)) fflags;
  (* always_ready *) method Bit#(32) nextPc;
  (* always_ready *) method Bool exception;
  (* always_ready *) method Bool flush;
  (* always_ready *) method Bool valid;
  method Action deq(Bool keep);
endinterface

interface ExecStage3;
  (* always_ready *) method Bit#(32) result;
  (* always_ready *) method Bool valid;
  method Action deq;
endinterface

interface ExecIfc#(numeric type numFwd);
  // Stage 1: put an alu request to the
  method Action enter(AluRequest alu, Bool rdy1, Bool rdy2);
  method Bool canEnter;

  interface ExecStage1 exec1;
  interface ExecStage2 exec2;
  interface ExecStage3 exec3;
endinterface

(* synthesize *)
module mkDummyExecUnit(ExecIfc#(0));
  method Action enter(AluRequest alu, Bool rdy1, Bool rdy2) = noAction();
  method canEnter = True;

  interface ExecStage1 exec1;
    method Maybe#(Bit#(32)) forward = Invalid;
    method Action wakeupRs1(Bit#(32) value) = noAction;
    method Action wakeupRs2(Bit#(32) value) = noAction;
    method Action deq = noAction;
    method Bool valid = True;
  endinterface

  interface ExecStage2 exec2;
    method Maybe#(Bit#(32)) forward = Invalid;
    method Action deq(Bool keep) = noAction;
    method Maybe#(Bit#(5)) fflags = ?;
    method CauseException cause = ?;
    method Bit#(32) nextPc = ?;
    method Bool exception = ?;
    method Bool valid = True;
    method Bool flush = ?;
  endinterface

  interface ExecStage3 exec3;
    method Action deq = noAction;
    method Bit#(32) result = ?;
    method Bool valid = True;
  endinterface
endmodule

(* synthesize *)
module mkExecAlu#(Bool lateAlu) (ExecIfc#(1));
  let alu1 <- mkAlu(True, True, True);
  Reg#(AluRequest) request1 <- mkRegU;
  Reg#(Bool) late1 <- mkRegU;

  Reg#(Maybe#(Bit#(32))) rs1_exec1[2] <- mkCReg(2, Invalid);
  Reg#(Maybe#(Bit#(32))) rs2_exec1[2] <- mkCReg(2, Invalid);

  Reg#(Bool) valid2[2] <- mkCReg(2, False);
  Reg#(AluResponse) response2_early <- mkRegU;
  Reg#(AluRequest) request2 <- mkRegU;
  Reg#(Bool) late2 <- mkRegU;

  AluResponse response2_late = execAlu(request2, True);
  AluResponse response2 = late2 && lateAlu ? response2_late : response2_early;

  Reg#(Bool) valid3[2] <- mkCReg(2, False);
  Reg#(AluRequest) request3 <- mkRegU;
  Reg#(Bit#(32)) value3 <- mkRegU;

  method canEnter = alu1.canEnter;
  method Action enter(AluRequest req, Bool rdy1, Bool rdy2);
    rs1_exec1[1] <= rdy1 ? Valid(req.rs1) : Invalid;
    rs2_exec1[1] <= rdy2 ? Valid(req.rs2) : Invalid;
    late1 <= !rdy1 || !rdy2;
    alu1.enter(req);
    request1 <= req;
  endmethod

  interface ExecStage1 exec1;
    method Action wakeupRs1(Bit#(32) value);
      if (!isValid(rs1_exec1[0]) && lateAlu) rs1_exec1[0] <= Valid(value);
    endmethod

    method Action wakeupRs2(Bit#(32) value);
      if (!isValid(rs2_exec1[0]) && lateAlu) rs2_exec1[0] <= Valid(value);
    endmethod

    method forward = alu1.canDeq && !(late1 && lateAlu) ? alu1.response.forward : Invalid;

    method valid = alu1.canDeq && !valid2[1] && isValid(rs1_exec1[1]) && isValid(rs2_exec1[1]);

    method Action deq
      if (alu1.canDeq && !valid2[1] && isValid(rs1_exec1[1]) && isValid(rs2_exec1[1]));
      AluRequest req = request1;
      req.rs1 = validValue(rs1_exec1[1]);
      req.rs2 = validValue(rs2_exec1[1]);
      request2 <= req;

      response2_early <= alu1.response;
      valid2[1] <= True;
      late2 <= late1;
      alu1.deq;
    endmethod
  endinterface

  interface ExecStage2 exec2;
    method valid = valid2[0] && !valid3[1];
    method forward = valid2[0] ? Valid(response2.rd) : Invalid;
    method exception = response2.exception;
    method fflags = response2.fflags;
    method cause = response2.cause;
    method flush = response2.flush;
    method nextPc = response2.pc;

    method Action deq(Bool commit) if (valid2[0] && !valid3[1]);
      if (commit) valid3[1] <= True;
      value3 <= response2.rd;
      request3 <= request2;
      valid2[0] <= False;
    endmethod
  endinterface

  interface ExecStage3 exec3;
    method valid = valid3[0];
    method result = value3;

    method Action deq if (valid3[0]);
      valid3[0] <= False;
    endmethod
  endinterface
endmodule

interface LsuIfc;
  interface ExecIfc#(0) exec;

  (* always_ready, always_enabled *)
  method Bit#(1) transmit;

  (* always_ready *) method DCacheStats stats;

  interface TLMaster#(32, 32, 8, 8, 8) cache_master;
  interface TLMaster#(32, 32, 8, 8, 8) mmio_master;
endinterface

(* synthesize *)
module mkLsu#(Bit#(8) cacheSource, Bit#(8) mmioSource) (LsuIfc);
  Reg#(Bool) valid3[2] <- mkCReg(2, False);
  Reg#(LsuRequest) request3 <- mkRegU;
  Reg#(Bit#(32)) value3 <- mkRegU;
  Reg#(Bool) mmio3 <- mkRegU;

  Reg#(Bool) valid1[2] <- mkCReg(2, False);
  Reg#(AluRequest) request1 <- mkRegU;
  Reg#(Bit#(32)) pc1 <- mkRegU;

  TxUART txUart <- mkTxUART(1_000_000 / 115200);

  DCache#(8, 8, 8) cache <- mkDCache(cacheSource);

  MmioController#(8, 8, 8) mmio <- mkMmioController(mmioSource);

  Reg#(CauseException) cause2 <- mkRegU;
  Reg#(LsuRequest) request2 <- mkRegU;
  Reg#(Bool) exception2 <- mkRegU;
  Reg#(Bit#(32)) pc2 <- mkRegU;
  Reg#(Bool) mmio2 <- mkRegU;

  interface ExecIfc exec;
    method canEnter = !valid1[1];
    method Action enter(AluRequest req, Bool rdy1, Bool rdy2) if (!valid1[1]);
      valid1[1] <= True;
      request1 <= req;
      pc1 <= req.pc;
    endmethod

    interface ExecStage1 exec1;
      method wakeupRs1(_) = noAction;
      method wakeupRs2(_) = noAction;
      method forward = Invalid;
      method valid = valid1[0] && cache.canLookup;

      method Action deq if (valid1[0] && cache.canLookup);
        valid1[0] <= False;
        pc2 <= pc1;

        let req = getLsuRequest(request1);

        DCacheOpcode opcode = case (req.opcode) matches
          Storec : Sc;
          Fence : Nop;
          Loadr : Lr;
          Store : St;
          Load : Ld;
          default : Amo;
        endcase;

        // Exception managment
        cause2 <= request1.instr.opcode == Load ? LoadAddressMisaligned : StoreAmoAddressMisaligned;
        if (!lsuRequestAligned(req)) opcode = Nop;
        exception2 <= !lsuRequestAligned(req);

        // Mmio access
        if (req.address < 'h80000000 && (opcode == Ld || opcode == St)) begin
          mmio2 <= True;
          opcode = Nop;
        end else begin
          mmio2 <= False;
        end

        DCacheAmo amo = case (req.opcode) matches
          Amominu : Minu;
          Amomaxu : Maxu;
          Amoswap : Swap;
          Amomin : Min;
          Amomax : Max;
          Amoand : And;
          Amoxor : Xor;
          Amoadd : Add;
          Amoor : Or;
        endcase;

        cache.lookup(DCacheReq{
          opcode: opcode,
          mask: lsuRequestMask(req),
          data: lsuRequestData(req),
          address: req.address,
          amo: amo
        });

        request2 <= req;
      endmethod
    endinterface

    interface ExecStage2 exec2;
      method forward =
        cache.valid && !mmio2 ? Valid(lsuRequestRd(request2, cache.response)) : Invalid;
      method valid = cache.valid && mmio.canEnq && !valid3[1];

      method flush = False;
      method cause = cause2;
      method nextPc = pc2 + 4;
      method fflags = Invalid;
      method exception = exception2;

      method Action deq(Bool commit) if (cache.valid && mmio.canEnq && !valid3[1]);
        value3 <= lsuRequestRd(request2, cache.response);
        let address = (request2.address - 'h80000000) >> 2;
        let mask = lsuRequestMask(request2);
        let data = lsuRequestData(request2);
        if (commit) valid3[1] <= True;
        request3 <= request2;
        mmio3 <= mmio2;

        cache.deq(commit);

        if (commit && mmio2) begin
          mmio.enq(DCacheReq{
            opcode: request2.opcode == Load ? Ld : St,
            mask: lsuRequestMask(request2),
            data: lsuRequestData(request2),
            address: request2.address,
            amo: ?
          });
        end

        Bool isUart = request2.opcode == Store && request2.address == 'h10000000 && mask[0] == 1;
        if (commit && isUart) begin
          //txUart.put(data[7:0]);
          $fflush(stdout);
        end
      endmethod
    endinterface

    interface ExecStage3 exec3;
      method valid = valid3[0] && (!mmio3 || mmio.valid);
      method result = mmio3 ? mmio.response : value3;

      method Action deq if (valid3[0]);
        if (mmio3) mmio.deq;
        valid3[0] <= False;
      endmethod
    endinterface
  endinterface

  interface cache_master = cache.master;
  interface mmio_master = mmio.master;

  method transmit = txUart.transmit;

  method stats = cache.stats;
endmodule
