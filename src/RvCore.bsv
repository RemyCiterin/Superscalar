import MultiRegFile :: *;
import RvBranchPred :: *;
import ForwardBRAM :: *;
import BuildVector :: *;
import BuildList :: *;
import ConfigReg :: *;
import BRAMCore :: *;
import RvDCache :: *;
import RvICache :: *;
import RvSystem :: *;
import RegFile :: *;
import RvInstr :: *;
import RvFetch :: *;
import RvExec :: *;
import Vector :: *;
import Assert :: *;
import RvAlu :: *;
import RvCSR :: *;
import UART :: *;
import Fifo :: *;

import RvFpu::*;

import Connectable :: *;
import TLTypes :: *;
import TLBram :: *;

interface CpuIfc;
  (* always_ready, always_enabled *)
  method Bit#(8) led;

  (* always_ready, always_enabled *)
  method Bit#(1) transmit;

  interface TLMaster#(32, 32, 8, 8, 0) icache_master;
  interface TLMaster#(32, 32, 8, 8, 8) dcache_master;
  interface TLMaster#(32, 32, 8, 8, 8) mmio_master;

  (* always_ready, always_enabled *) method Action setExternalInterrupt(Bool set);
  (* always_ready, always_enabled *) method Action setSoftwareInterrupt(Bool set);
  (* always_ready, always_enabled *) method Action setTimerInterrupt(Bool set);
endinterface

typedef struct {
  Super#(RvInstr) instr;
  Super#(Bit#(32)) uid;
} ExecEntry deriving(Bits);

typedef struct {
  Epoch epoch;
  Bit#(32) nextPc;
  BranchPredTrain train;
  CauseException ecause;
  CauseInterrupt icause;
  Bool exception;
  Bool interrupt;
  Bit#(32) tval;
  Bit#(32) pc;
} RedirectData deriving(Bits);

(* synthesize *)
module mkCPU#(Bit#(32) hart, Bit#(8) isource, Bit#(8) dsource, Bit#(8) mmio_source) (CpuIfc);
  Bool debug = False;
  Bool logTrace = False;
  Bool supportFloat = True;
  Bool useLateIssue = False;
  Bool useForwarding = True;
  Bool useMoveForwarding = False;

  Reg#(Bit#(32)) cycle <- mkConfigReg(0);

  Reg#(Bit#(32)) instret <- mkConfigReg(0);

  Reg#(File) trace_file <- mkReg(InvalidFile);

  rule init_log if (cycle == 0 && logTrace);
    let log <- $fopen("trace.txt");
    $fdisplay(log, "Kanata 0004");
    trace_file <= log;
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Define system registers
  ////////////////////////////////////////////////////////////////////////////
  let system <- mkSystemUnit(hart);
  Reg#(AluRequest) csrExec2 <- mkRegU;
  Reg#(Bit#(32)) csrExec3 <- mkRegU;

  rule incrCycle;
    cycle <= cycle + 1;
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Register file definition (2*n read ports, and n write ports)
  ////////////////////////////////////////////////////////////////////////////
  MultiRF#(TMul#(3, SupSize), SupSize, ArchReg, Bit#(32))
    regFile <- mkForwardMultiRF(0, supportFloat ? 63 : 31);

  ////////////////////////////////////////////////////////////////////////////
  // Epoch: every instruction with an epoch different than the current counter
  // must be flush
  ////////////////////////////////////////////////////////////////////////////
  Reg#(Epoch) epoch <- mkConfigReg(0);

  ////////////////////////////////////////////////////////////////////////////
  // Pipeline front-end
  ////////////////////////////////////////////////////////////////////////////
  Reg#(RedirectData) redirectData <- mkRegU;
  Reg#(Bool) redirectState <- mkReg(False);
  FetchIfc fetch <- mkFetch(isource);
  DecodeIfc decode <- mkDecode(useMoveForwarding);

  ////////////////////////////////////////////////////////////////////////////
  // Define system registers
  ////////////////////////////////////////////////////////////////////////////
  DispatchBuffer dispatchBuffer <- mkDispatchBuffer;
  DispatchBuffer commitBuffer <- mkDispatchBuffer;
  DispatchBuffer execBuffer <- mkDispatchBuffer;
  Buffer#(ExecEntry) wbBuffer <- mkBuffer;

  ////////////////////////////////////////////////////////////////////////////
  // Define execution units
  ////////////////////////////////////////////////////////////////////////////
  Vector#(SupSize, ExecIfc#(1)) alu <- replicateM(mkExecAlu(useLateIssue));

  let lsu_ifc <- mkLsu(dsource, mmio_source);
  let uart = lsu_ifc.transmit;
  let lsu = lsu_ifc.exec;

  ExecIfc#(0) fpu;
  if (supportFloat) fpu <- mkFpu;
  else fpu <- mkDummyExecUnit;

  ////////////////////////////////////////////////////////////////////////////
  // Scoreboard/bypass logic: ensure that an instruction can't start without
  // knowing it's operands, and propagate operands from the last stages of the
  // pipeline to the register-read stage.
  //
  // The entries of the scoreboard are from oldest to youngest
  //
  // This stage is also in charge of propagating data from the write-back
  // stage and forwarding circuit to the late ALUs operands.
  ////////////////////////////////////////////////////////////////////////////
  List#(RWire#(Tuple2#(ArchReg, Maybe#(Bit#(32)))))
    scoreboard <- List::replicateM(3*supSize, mkRWire);

  (* fire_when_enabled, no_implicit_conditions *)
  rule scoreboard_canon;
    Vector#(SupSize, Maybe#(Bit#(32))) wakeupRs1Ex1 = replicate(Invalid);
    Vector#(SupSize, Maybe#(Bit#(32))) wakeupRs2Ex1 = replicate(Invalid);

    // Stage 2
    for (Integer i=0; i < supSize; i = i + 1) if (wbBuffer.mask[i]) begin
      RvInstr instr = wbBuffer.instr[i];
      Maybe#(Bit#(32)) result = ?;
      ArchReg rd = instr.rd;

      if (instr.isSystem) result = Valid(csrExec3);
      else if (instr.isMemAccess)
        result = lsu.exec3.valid ? Valid(lsu.exec3.result) : Invalid;
      else if (supportFloat && instr.isFpu)
        result = fpu.exec3.valid ? Valid(fpu.exec3.result) : Invalid;
      else result = alu[i].exec3.valid ? Valid(alu[i].exec3.result) : Invalid;

      scoreboard[i].wset(tuple2(rd, result));

      for (Integer j=0; j < supSize; j = j + 1) begin
        if (rd == execBuffer.instr[j].rs1) wakeupRs1Ex1[j] = result;
        if (rd == execBuffer.instr[j].rs2) wakeupRs2Ex1[j] = result;
      end
    end

    // Stage 2
    for (Integer i=0; i < supSize; i = i + 1)
    if (commitBuffer.mask[i] && commitBuffer.epoch == epoch) begin
      RvInstr instr = commitBuffer.instr[i];
      Maybe#(Bit#(32)) result = ?;
      ArchReg rd = instr.rd;

      if (instr.isSystem) result = Invalid;
      else if (instr.isMemAccess) result = lsu.exec2.forward;
      else if (supportFloat && instr.isFpu) result = fpu.exec2.forward;
      else result = alu[i].exec2.forward;

      scoreboard[supSize+i].wset(tuple2(rd, result));

      for (Integer j=0; j < supSize; j = j + 1) begin
        if (rd == execBuffer.instr[j].rs1) wakeupRs1Ex1[j] = result;
        if (rd == execBuffer.instr[j].rs2) wakeupRs2Ex1[j] = result;
      end
    end

    // Stage 1
    for (Integer i=0; i < supSize; i = i + 1)
    if (execBuffer.mask[i] && execBuffer.epoch == epoch) begin
      RvInstr instr = execBuffer.instr[i];
      Maybe#(Bit#(32)) result = ?;
      ArchReg rd = instr.rd;

      if (instr.isSystem) result = Invalid;
      else if (instr.isMemAccess) result = lsu.exec1.forward;
      else if (supportFloat && instr.isFpu) result = fpu.exec1.forward;
      else result = alu[i].exec1.forward;

      scoreboard[2*supSize+i].wset(tuple2(rd, result));

      for (Integer j=0; j < supSize; j = j + 1) begin
        if (j > i && rd == execBuffer.instr[j].rs1) wakeupRs1Ex1[j] = result;
        if (j > i && rd == execBuffer.instr[j].rs2) wakeupRs2Ex1[j] = result;
      end
    end

    for (Integer j=0; j < supSize; j = j + 1)
    if (useLateIssue && execBuffer.epoch == epoch) begin
      if (wakeupRs1Ex1[j] matches tagged Valid .d) alu[j].exec1.wakeupRs1(d);
      if (wakeupRs2Ex1[j] matches tagged Valid .d) alu[j].exec1.wakeupRs2(d);
    end

    for (Integer j=0; j < supSize; j = j + 1)
    if (useLateIssue && execBuffer.epoch != epoch) begin
      alu[j].exec1.wakeupRs1(?);
      alu[j].exec1.wakeupRs2(?);
    end
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Front-end stages connections
  ////////////////////////////////////////////////////////////////////////////
  rule fetch2decode;
    let data <- fetch.get;
    decode.put(data);

    if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
    for (Integer i=0; i < supSize; i = i + 1) if (data.mask[i]) begin
      if (logTrace) $fdisplay(trace_file, "I %d %d 0", data.uid[i], data.uid[i]);
      if (logTrace) $fdisplay(trace_file, "S %d 0 D", data.uid[i]);
    end
  endrule

  rule decode2buffer;
    Bundle data <- decode.get;
    if (!supportFloat) begin
      for (Integer i=0; i < supSize; i = i + 1) begin
        if (data.instr[i].rs1.float) data.exception[i] = True;
        if (data.instr[i].rs2.float) data.exception[i] = True;
        if (data.instr[i].rs3.float) data.exception[i] = True;
        if (data.instr[i].rd.float) data.exception[i] = True;
        if (data.instr[i].isFpu) data.exception[i] = True;
      end
    end
    dispatchBuffer.put(data);

    if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
    for (Integer i=0; i < supSize; i = i + 1) if (data.mask[i]) begin
      if (logTrace) $fdisplay(trace_file, "E %d 0 D", data.uid[i]);
      if (logTrace) $fdisplay(trace_file, "S %d 0 Is", data.uid[i]);
    end
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Execution stage to write-back stage
  ////////////////////////////////////////////////////////////////////////////
  rule execRl if (execBuffer.mask != replicate(False));
    Bool stop = False;
    Bool useMem = False;
    Bool useSys = False;
    Bool useFpu = False;
    Super#(Bool) consumed = replicate(False);

    for (Integer i=0; i < supSize; i = i + 1) if (!stop && execBuffer.mask[i]) begin
      RvInstr instr = execBuffer.instr[i];
      Bit#(32) uid = execBuffer.uid[i];

      Bool rdy = True;
      if (instr.isFpu && useFpu) rdy = False;
      if (instr.isSystem && useSys) rdy = False;
      if (instr.isMemAccess && useMem) rdy = False;
      if (instr.isMemAccess && !lsu.exec1.valid) rdy = False;
      if (instr.isSystem && !system.exec.canEnter) rdy = False;
      if (supportFloat && instr.isFpu && !fpu.exec1.valid) rdy = False;
      if (!instr.isMemAccess && !instr.isFpu && !instr.isSystem && !alu[i].exec1.valid) rdy = False;

      if (!rdy) stop = True;

      if (rdy) begin
        if (instr.isMemAccess) begin
          lsu.exec1.deq;
          useMem = True;
        end else if (supportFloat && instr.isFpu) begin
          fpu.exec1.deq;
          useFpu = True;
        end else if (instr.isSystem) begin
          system.exec.enter(csrExec2, Machine);
          useSys = True;
        end else begin
          alu[i].exec1.deq;
        end

        consumed[i] = True;
        if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
        if (logTrace) $fdisplay(trace_file, "E %d 0 Ex", uid);
        if (logTrace) $fdisplay(trace_file, "S %d 0 C", uid);
      end
    end

    execBuffer.consume(consumed);
    commitBuffer.put(Bundle{
      bprediction: execBuffer.bprediction,
      exception: execBuffer.exception,
      bstate: execBuffer.bstate,
      instr: execBuffer.instr,
      epoch: execBuffer.epoch,
      cause: execBuffer.cause,
      uid: execBuffer.uid,
      pc: execBuffer.pc,
      mask: consumed
    });
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Write-back instructions: must be in-order as the pipeline may contains
  // multiple instructions with the same destination register
  ////////////////////////////////////////////////////////////////////////////
  rule writeBackRl if (wbBuffer.mask != replicate(False));
    Bool stop = False;
    Bool useMem = False;
    Bool useSys = False;
    Bool useFpu = False;
    Super#(Bool) consumed = replicate(False);

    for (Integer i=0; i < supSize; i = i + 1) if (!stop && wbBuffer.mask[i]) begin
      RvInstr instr = wbBuffer.instr[i];
      Bit#(32) uid = wbBuffer.uid[i];
      ArchReg rd = instr.rd;

      Bool rdy = True;
      if (instr.isFpu && useFpu) rdy = False;
      if (instr.isSystem && useSys) rdy = False;
      if (instr.isMemAccess && useMem) rdy = False;
      if (instr.isMemAccess && !lsu.exec3.valid) rdy = False;
      if (supportFloat && instr.isFpu && !fpu.exec3.valid) rdy = False;
      if (!instr.isMemAccess && !instr.isFpu && !instr.isSystem && !alu[i].exec3.valid) rdy = False;

      if (!rdy) stop = True;

      if (rdy) begin
        Bit#(32) result = ?;

        if (instr.isMemAccess) begin
          result = lsu.exec3.result;
          lsu.exec3.deq;
          useMem = True;
        end else if (supportFloat && instr.isFpu) begin
          result = fpu.exec3.result;
          fpu.exec3.deq;
          useFpu = True;
        end else if (instr.isSystem) begin
          result = csrExec3;
          useSys = True;
        end else begin
          result = alu[i].exec3.result;
          alu[i].exec3.deq;
        end

        if (debug && rd != 0) begin
          $display("        ", hart, ":", showReg(rd), " <= %h", result);
        end

        if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
        if (logTrace) $fdisplay(trace_file, "E %d 0 Wb", uid);

        if (rd != 0) regFile.writePorts[i].request(rd, result);
        consumed[i] = True;
      end
    end

    wbBuffer.consume(consumed);
  endrule

  Reg#(Bit#(32)) commitPc <- mkReg('h80000000);

  Reg#(Bit#(32)) forwardProgess <- mkReg(0);

  rule dead_lock if (forwardProgess >= 1000000);
    $display("dead lock at %h", commitPc);
    $finish();
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Send commit-buffer entries to the write-back stage, or redirect the pipeline
  // in case of an exception/misprediction
  ////////////////////////////////////////////////////////////////////////////
  rule commit if ( commitBuffer.mask != replicate(False) && !redirectState );
    Bool stop = False;
    Bool useMem = False;
    Bool useSys = False;
    Bool useFpu = False;
    Bit#(64) incrInstret = 0;
    Bit#(32) currentPc = commitPc;
    Bit#(32) instrCounter = instret;
    Super#(Bool) consumed = replicate(False);
    Super#(Bool) commited = replicate(False);
    Bool flush = commitBuffer.epoch != epoch;

    for (Integer i=0; i < supSize; i = i + 1) if (!stop && commitBuffer.mask[i]) begin
      RvInstr instr = commitBuffer.instr[i];
      Bit#(32) uid = commitBuffer.uid[i];
      let pc = commitBuffer.pc[i];
      ArchReg rd = instr.rd;

      dynamicAssert(flush || pc == currentPc, "control flow error");

      let rdy = !(instr.isMemAccess && useMem);

      if (!instr.isMemAccess && !instr.isSystem && !instr.isFpu && !alu[i].exec2.valid) rdy = False;
      if (supportFloat && instr.isFpu && !fpu.exec2.valid) rdy = False;
      if (instr.isMemAccess && !lsu.exec2.valid) rdy = False;
      if (instr.isSystem && !system.exec.canDeq) rdy = False;
      if (instr.isSystem && useSys) rdy = False;
      if (instr.isFpu && useFpu) rdy = False;
      if (!rdy) stop = True;

      let exception = alu[i].exec2.exception;
      let redirect = alu[i].exec2.flush;
      let fflags = alu[i].exec2.fflags;
      let nextPc = alu[i].exec2.nextPc;
      let cause = alu[i].exec2.cause;

      if (instr.isMemAccess) begin
        exception = lsu.exec2.exception;
        redirect = lsu.exec2.flush;
        nextPc = lsu.exec2.nextPc;
        fflags = lsu.exec2.fflags;
        cause = lsu.exec2.cause;
      end

      if (supportFloat && instr.isFpu) begin
        exception = fpu.exec2.exception;
        redirect = fpu.exec2.flush;
        nextPc = fpu.exec2.nextPc;
        fflags = fpu.exec2.fflags;
        cause = fpu.exec2.cause;
      end

      if (instr.isSystem) begin
        exception = system.exec.response.exception;
        redirect = system.exec.response.flush;
        fflags = system.exec.response.fflags;
        cause = system.exec.response.cause;
        nextPc = system.exec.response.pc;
      end

      if (commitBuffer.exception[i]) begin
        cause = commitBuffer.cause[i];
        exception = True;
      end

      if (rdy) begin
        consumed[i] = True;
        commited[i] = !exception && !flush;
        if (!flush) instrCounter = instrCounter + 1;
        if (!flush) incrInstret = incrInstret + 1;

        if (debug && !flush) begin
          $write(cycle, " %d commit 0x%h: ", hart, pc);
          displayRvInstr(instr); $display("");
        end

        if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
        if (logTrace) $fdisplay(trace_file, "E %d 0 C", uid);
        if (!exception && !flush && logTrace) $fdisplay(trace_file, "S %d 0 Wb", uid);

        if (False && exception && !flush) begin
          $display(
            "pc: %h cycle: %d instret: %d mis-pred: %d",
            pc, cycle, instret, fetch.numMisPred
          );
          $display(
            "  i-hit: %d i-mis: %d d-hit: %d d-mis: %d",
            fetch.stats.hit, fetch.stats.mis, lsu_ifc.stats.hit, lsu_ifc.stats.mis,
            fshow(instr.opcode)
          );
        end

        if (instr.isMemAccess) begin
          lsu.exec2.deq(!exception && !flush);
          useMem = True;
        end else if (supportFloat && instr.isFpu) begin
          fpu.exec2.deq(!exception && !flush);
          useFpu = True;
        end else if (instr.isSystem) begin
          csrExec3 <= system.exec.response.rd;
          system.exec.deq(!exception && !flush);
          if (instr.opcode == FenceI) fetch.flush;
          useSys = True;
        end else begin
          alu[i].exec2.deq(!exception && !flush);
        end

        if (!flush) currentPc = nextPc;

        // Misprediction: redirect pipeline
        if (!flush) begin
          if (exception || nextPc != commitBuffer.bprediction[i] || redirect) begin
            if (debug) $display("           %d redirect from 0x%h to 0x%h", hart, pc, nextPc);

            redirectState <= True;
            redirectData <= RedirectData{
              nextPc: nextPc,
              epoch: epoch+1,
              pc: pc,
              exception: exception,
              interrupt: False,
              ecause: cause,
              icause: ?,
              tval: ?,
              train: BranchPredTrain{
                instrs: Valid(commitBuffer.instr),
                state: commitBuffer.bstate,
                nextPc: nextPc,
                mask: consumed,
                pc: pc
              }
            };

            flush = True;
          end
        end
      end
    end

    forwardProgess <= consumed == replicate(False) ? forwardProgess+1 : 0;
    wbBuffer.put(commited, ExecEntry{instr: commitBuffer.instr, uid: commitBuffer.uid});
    commitBuffer.consume(consumed);
    system.incrret(incrInstret);
    instret <= instrCounter;
    commitPc <= currentPc;
  endrule


  ////////////////////////////////////////////////////////////////////////////
  // Redirect the fetch stage to a new program counter
  ////////////////////////////////////////////////////////////////////////////
  rule redirect if (redirectState);
    if (redirectData.exception) begin
      let nextPc <- system.exception(redirectData.pc, redirectData.ecause, redirectData.tval);
      fetch.redirect(nextPc, redirectData.epoch);
      commitPc <= nextPc;
    end else if (redirectData.interrupt) begin
      let nextPc <- system.interrupt(redirectData.pc, redirectData.icause, redirectData.tval);
      fetch.redirect(nextPc, redirectData.epoch);
      commitPc <= nextPc;
    end else begin
      fetch.redirect(redirectData.nextPc, redirectData.epoch);
    end

    fetch.trainMis(redirectData.train);
    redirectState <= False;
    epoch <= epoch + 1;
  endrule

  ////////////////////////////////////////////////////////////////////////////
  // Enter new instruction to the pipeline, also detect read-after-write hazard
  // and forward operands using the values in the scoreboard
  ////////////////////////////////////////////////////////////////////////////
  rule flush_dispatch if (dispatchBuffer.mask != replicate(False) && dispatchBuffer.epoch != epoch);
    dispatchBuffer.consume(dispatchBuffer.mask);

    for (Integer i=0; i < supSize; i = i + 1) if (dispatchBuffer.mask[i]) begin
      Bit#(32) uid = dispatchBuffer.uid[i];

      if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
      if (logTrace) $fdisplay(trace_file, "E %d 0 Is", uid);
    end
  endrule

  rule dispatch if (dispatchBuffer.mask != replicate(False) && dispatchBuffer.epoch == epoch);
    Bool stop = False;
    Bool useMem = False;
    Bool useSys = False;
    Bool useFpu = False;
    Super#(Bool) consumed = replicate(False);

    for (Integer i=0; i < supSize; i = i + 1) if (!stop && dispatchBuffer.mask[i]) begin
      RvInstr instr = dispatchBuffer.instr[i];
      Bit#(32) uid = dispatchBuffer.uid[i];
      let pc = dispatchBuffer.pc[i];

      ArchReg rs1 = instr.rs1;
      ArchReg rs2 = instr.rs2;
      ArchReg rs3 = instr.rs3;
      ArchReg rd = instr.rd;

      // Check if we are ready to schedule the instruction
      Bit#(32) op1 <- regFile.readPorts[3*i].request(rs1);
      Bit#(32) op2 <- regFile.readPorts[3*i+1].request(rs2);
      Bit#(32) op3 <- regFile.readPorts[3*i+2].request(rs3);
      if (!supportFloat || rs3 == 0) op3 = 0;
      if (rs1 == 0) op1 = 0;
      if (rs2 == 0) op2 = 0;

      Bool rdy = True;
      Bool rdy1 = True;
      Bool rdy2 = True;
      Bool rdy3 = True;

      Integer len = List::length(scoreboard);
      for (Integer j=0; j < len; j = j + 1) begin
        if (scoreboard[j].wget matches tagged Valid {.r, .d} &&& r != 0 && r == rs1) begin
          op1 = validValue(d);
          rdy1 = isValid(d);
        end

        if (scoreboard[j].wget matches tagged Valid {.r, .d} &&& r != 0 && r == rs2) begin
          op2 = validValue(d);
          rdy2 = isValid(d);
        end

        if (supportFloat) begin
          if (scoreboard[j].wget matches tagged Valid {.r, .d} &&& r != 0 && r == rs3) begin
            op3 = validValue(d);
            rdy3 = isValid(d);
          end
        end
      end

      for (Integer j=0; j < i; j = j + 1) if (dispatchBuffer.mask[j]) begin
        if (rs1 != 0 && rs1 == dispatchBuffer.instr[j].rd) rdy1 = False;
        if (rs2 != 0 && rs2 == dispatchBuffer.instr[j].rd) rdy2 = False;
        if (rs3 != 0 && rs3 == dispatchBuffer.instr[j].rd) rdy3 = False;
        if (rd != 0 && rd == dispatchBuffer.instr[j].rd) rdy = False;
      end

      if ((!rdy1 || !rdy2 || !rdy3) && !useLateIssue) rdy = False;
      if ((!rdy1 || !rdy2 || !rdy3) && !supportLateIssue(instr.opcode) && useLateIssue) rdy = False;

      if (supportFloat && !fpu.canEnter && instr.isFpu) rdy = False;
      if (!lsu.canEnter && instr.isMemAccess) rdy = False;
      if (useMem && instr.isMemAccess) rdy = False;
      if (useSys && instr.isSystem) rdy = False;
      if (useFpu && instr.isFpu) rdy = False;
      if (!alu[i].canEnter) rdy = False;
      if (!rdy) stop = True;

      if (rdy) begin
        consumed[i] = True;
        if (logTrace) $fdisplay(trace_file, "C=%d", cycle);
        if (logTrace) $fdisplay(trace_file, "E %d 0 Is", uid);
        if (logTrace) $fdisplay(trace_file, "S %d 0 Ex", uid);
        if (logTrace) $fdisplay(
          trace_file,
          "L %d 0 0x%h: ", uid, pc,
          " ", fshow(instr.opcode),
          " ", showReg(rd),
          " ", showReg(rs1),
          " ", showReg(rs2)
        );

        let aluReq = AluRequest{
          frm: system.frm,
          instr: instr,
          rs1: op1,
          rs2: op2,
          rs3: op3,
          pc: pc
        };

        if (instr.isSystem) begin
          csrExec2 <= aluReq;
          useSys = True;
        end else if (instr.isMemAccess) begin
          lsu.enter(aluReq, rdy1, rdy2);
          useMem = True;
        end else if (supportFloat && instr.isFpu) begin
          fpu.enter(aluReq, rdy1, rdy2);
          useFpu = True;
        end else begin
          alu[i].enter(aluReq, rdy1, rdy2);
        end
      end
    end

    dispatchBuffer.consume(consumed);
    execBuffer.put(Bundle{
      bprediction: dispatchBuffer.bprediction,
      exception: dispatchBuffer.exception,
      bstate: dispatchBuffer.bstate,
      instr: dispatchBuffer.instr,
      epoch: dispatchBuffer.epoch,
      cause: dispatchBuffer.cause,
      uid: dispatchBuffer.uid,
      pc: dispatchBuffer.pc,
      mask: consumed
    });
  endrule

  method transmit = uart;
  method led = 0;

  interface icache_master = fetch.master;
  interface dcache_master = lsu_ifc.cache_master;
  interface mmio_master = lsu_ifc.mmio_master;

  method setTimerInterrupt = system.setTimerInterrupt;
  method setExternalInterrupt = system.setExternalInterrupt;
  method setSoftwareInterrupt = system.setSoftwareInterrupt;
endmodule
