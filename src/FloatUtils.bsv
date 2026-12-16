////////////////////////////////////////////////////////////////////////////////
//  Filename    : FloatUtils.bsv
//  Description  : Re-export unexported functions in FloatingPoint.bsv
//            to implement alternative versions with different choice of
//            fmax/pipeline length
////////////////////////////////////////////////////////////////////////////////

// Notes :
// increasing exp = right shift sfd
// decreasing exp = left shift sfd

////////////////////////////////////////////////////////////////////////////////
/// Imports
////////////////////////////////////////////////////////////////////////////////
import Real          ::*;
import Vector        ::*;
import BUtils        ::*;
import GetPut        ::*;
import ClientServer    ::*;
import FIFO          ::*;
import FixedPoint      ::*;
import FloatingPoint    ::*;

////////////////////////////////////////////////////////////////////////////////
/// Exports
////////////////////////////////////////////////////////////////////////////////


////////////////////////////////////////////////////////////////////////////////
/// Functions
////////////////////////////////////////////////////////////////////////////////
// Zero extend a quantity by padding on the LSB side.
function Bit#(m) zExtendLSB(Bit#(n) value) provisos( Add#(n,m,k) );
  Bit#(k) out = { value, 0 };
  return out[valueof(k)-1:valueof(n)];
endfunction

// Zero extend and change type by padding on the LSB side (of bits instance)
function a cExtendLSB(b value) provisos( Bits#(a,sa), Bits#(b,sb) );
  let out = unpack(zExtendLSB(pack(value)));
  return out;
endfunction

function Bool isNaNOrInfinity( FloatingPoint#(e,m) din );
  return (din.exp == '1);
endfunction

// Returns the 1-based index (or 0 if not found) of the first 1
// from the MSB down.
function Integer findIndexOneMSB_( Bit#(s) din );
  Vector#(s, Bit#(1)) v = unpack(din);
  Integer result = 0;
  for(Integer i = 0; i < valueof(s); i = i + 1) begin
    if (v[i] == 1) result = i + 1;
  end
  return result;
endfunction

function UInt#(l) findIndexOneMSB( Bit#(s) din )
  provisos(Add#(_, 1, s), Log#(s, logs), Add#(logs,1,l));
  Vector#(s, Bit#(1)) v = unpack(reverseBits(din));
  if (findElem(1'b1, v) matches tagged Valid .ridx) begin
    return fromInteger(valueOf(s)) - cExtend(ridx);
  end
  else begin
    return 0;
  end
endfunction

// Returns the 1-based index (or 0 if not found) of the first 1
// from the LSB up.
function Integer findIndexOneLSB_( Bit#(s) din );
  Vector#(s, Bit#(1)) v = unpack(din);
  Integer result = 0;
  Bool done = False;
  for(Integer i = 0; i < valueof(s); i = i + 1) begin
    if (v[i] == 1)  done = True;
    else if (!done) result = i + 1;
  end
  return (done) ? result : 0;
endfunction

function UInt#(l) findIndexOneLSB( Bit#(s) din )
  provisos(Add#(_, 1, s), Log#(s, logs), Add#(logs,1,l));
  Vector#(s, Bit#(1)) v = unpack(din);
  if (findElem(1'b1, v) matches tagged Valid .ridx) begin
    return cExtend(ridx);
  end
  else begin
    return 0;
  end
endfunction

//function Integer bias(FloatingPoint#(e,m) din);
//  return (2 ** (valueof(e)-1)) - 1;
//endfunction
//
//function Bit#(e) unbias( FloatingPoint#(e,m) din );
//  return (din.exp - fromInteger(bias(din)));
//endfunction
//
//function Integer minexp( FloatingPoint#(e,m) din );
//  return 1-bias(din);
//endfunction
//
//function Integer minexp_subnormal( FloatingPoint#(e,m) din );
//  return minexp(din)-valueof(m);
//endfunction
//
//function Integer maxexp( FloatingPoint#(e,m) din );
//  return bias(din);
//endfunction

function FloatingPoint#(e,m) rightshift( FloatingPoint#(e,m) din, Bit#(e) amt )
  provisos(  Add#(m, 4, m4)
     , Add#(m4, m, x)
     );
  Bit#(x) sfd = cExtendLSB({ getHiddenBit(din), din.sfd });
  Bit#(1) hidden;
  Bit#(m) s;
  Bit#(m) rest;
  { hidden, s, rest } = cExtendLSB(sfd >> amt);
  din.sfd   = s;
  return din;
endfunction


function Tuple2#(FloatingPoint#(e,m),Exception)
  round(RoundMode rmode, FloatingPoint#(e,m) din, Bit#(2) guard)
  provisos(Add#(m, 1, m1), Add#(m, 2, m2));

  FloatingPoint#(e,m) out = defaultValue;
  Exception exc = defaultValue;

  if (isNaNOrInfinity(din)) begin
    out = din;
  end else begin
    let din_inc = din;
    Bit#(TAdd#(m,2)) sfd = unpack({1'b0, getHiddenBit(din), din.sfd}) + 1;

    if (msb(sfd) == 1) begin
      if (din.exp == fromInteger(maxexp(din) + bias(out))) begin
        din_inc = infinity(din_inc.sign);
      end else begin
        din_inc.exp = din_inc.exp + 1;
        din_inc.sfd = truncate(sfd >> 1);
      end
    end else if ((din.exp == 0) && (truncateLSB(sfd) == 2'b01)) begin
      din_inc.exp = 1;
      din_inc.sfd = truncate(sfd);
    end else begin
      din_inc.sfd = truncate(sfd);
    end

    if (guard != 0) exc.inexact = True;

    case(rmode)
      Rnd_Nearest_Even: begin
        case (guard)
          'b00: out = din;
          'b01: out = din;
          'b10: out = (lsb(din.sfd) == 1) ? din_inc : din;
          'b11: out = din_inc;
        endcase
      end
      Rnd_Nearest_Away_Zero: begin
        case (guard)
          'b00: out = din;
          'b01: out = din;
          'b10: out = din_inc;
          'b11: out = din_inc;
        endcase
      end
      Rnd_Plus_Inf: begin
        if (guard == 0)
          out = din;
        else if (din.sign)
          out = din;
        else
          out = din_inc;
      end
      Rnd_Minus_Inf: begin
        if (guard == 0) out = din;
        else if (din.sign) out = din_inc;
        else out = din;
      end
      Rnd_Zero: out = din;
    endcase
  end

  if (isInfinity(out)) exc.overflow = True;

  return tuple2(out,exc);
endfunction

function Tuple3#(FloatingPoint#(e,m),Bit#(2),Exception)
  normalize(FloatingPoint#(e,m) din, Bit#(x) sfdin)
  provisos(Add#(1, a__, x), Add#(m, b__, x), Add#(c__, TLog#(TAdd#(1, x)), TAdd#(e, 1)));

  FloatingPoint#(e,m) out = din;
  Bit#(2) guard = 0;
  Exception exc = defaultValue;

  Int#(TAdd#(e,1)) exp =
    isSubNormal(out) ? fromInteger(minexp(out)) : signExtend(unpack(unbias(out)));
  let zeros = countZerosMSB(sfdin);

  if ((zeros == 0) && (exp == fromInteger(maxexp(out)))) begin
    out.exp = maxBound - 1;
    out.sfd = maxBound;
    guard = '1;
    exc.overflow = True;
    exc.inexact = True;
  end else begin
    if (zeros == 0) begin
      // carry, no sfd adjust necessary
      if (out.exp == 0) out.exp = 2;
      else out.exp = out.exp + 1;

      // carry bit
      sfdin = sfdin << 1;
    end else if (zeros == 1) begin
      // already normalized
      if (out.exp == 0) out.exp = 1;

      // carry, hidden bits
      sfdin = sfdin << 2;
    end else if (zeros == fromInteger(valueOf(x))) begin
      // exactly zero
      out.exp = 0;
    end else begin
      // try to normalize
      Int#(TAdd#(e,1)) shift = zeroExtend(unpack(pack(zeros - 1)));
      Int#(TAdd#(e,1)) maxshift = exp - fromInteger(minexp(out));

      if (shift > maxshift) begin
        // result will be subnormal

        sfdin = sfdin << maxshift;
        out.exp = 0;
      end else begin
        // result will be normal

        sfdin = sfdin << shift;
        out.exp = out.exp - truncate(pack(shift));
      end

      // carry, hidden bits
      sfdin = sfdin << 2;
    end

    out.sfd = unpack(truncateLSB(sfdin));
    sfdin = sfdin << fromInteger(valueOf(m));

    guard[1] = unpack(truncateLSB(sfdin));
    sfdin = sfdin << 1;

    guard[0] = |sfdin;
  end

  if ((out.exp == 0) && (guard != 0)) exc.underflow = True;
  return tuple3(out,guard,exc);
endfunction

////////////////////////////////////////////////////////////////////////////////
/// Pipelined Floating Point Adder
////////////////////////////////////////////////////////////////////////////////
typedef struct {
  Maybe#(FloatingPoint#(e,m)) res;
  Exception exc;
  RoundMode rmode;
} CommonState#(numeric type e, numeric type m) deriving (Bits, Eq);

function Bit#(1) getHiddenBit(FloatingPoint#(e,m) f);
  return isSubNormal(f) ? 0 : 1;
endfunction

function Integer bias(FloatingPoint#(e,m) din);
  return (2 ** (valueof(e)-1)) - 1;
endfunction

function Bit#(e) unbias( FloatingPoint#(e,m) din );
  return (din.exp - fromInteger(bias(din)));
endfunction

function Integer minexp( FloatingPoint#(e,m) din );
  return 1-bias(din);
endfunction

function Integer maxexp( FloatingPoint#(e,m) din );
  return bias(din);
endfunction

function Integer minexp_subnormal( FloatingPoint#(e,m) din );
  return minexp(din)-valueof(m);
endfunction
