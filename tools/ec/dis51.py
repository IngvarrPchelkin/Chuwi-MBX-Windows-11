#!/usr/bin/env python3
"""Minimal 8051 disassembler (linear + helpers) for ITE EC images."""
import sys
SFR={0x80:'P0',0x81:'SP',0x82:'DPL',0x83:'DPH',0x87:'PCON',0x88:'TCON',0x89:'TMOD',0x8A:'TL0',0x8B:'TL1',0x8C:'TH0',0x8D:'TH1',0x90:'P1',0x98:'SCON',0x99:'SBUF',0xA0:'P2',0xA8:'IE',0xB0:'P3',0xB8:'IP',0xD0:'PSW',0xE0:'ACC',0xF0:'B'}
def d(a): return SFR.get(a,'%02Xh'%a)
def bit(b):
    if b<0x80: return '%02Xh.%d'%(0x20+(b>>3),b&7)
    return '%s.%d'%(d(b&0xF8),b&7)
def decode(mem,pc,base=0):
    """mem: bytes; pc: index in mem; base: cpu address of mem[0]. returns (len, text, kind, target)"""
    op=mem[pc]; b1=mem[pc+1] if pc+1<len(mem) else 0; b2=mem[pc+2] if pc+2<len(mem) else 0
    cpu=base+pc
    def rel(off,l):
        return (cpu+l+(off-256 if off>127 else off))&0xFFFF
    lo=op&0x0F; hi=op>>4
    # AJMP/ACALL
    if lo==1:
        tgt=((cpu+2)&0xF800)|((op>>5)<<8)|b1
        if hi&1: return 2,'ACALL %04X'%tgt,'call',tgt
        return 2,'AJMP  %04X'%tgt,'jmp',tgt
    rn = lambda: ('R%d'%(op&7)) if lo>=8 else ('@R%d'%(op&1))
    T={0x00:(1,'NOP'),0x02:(3,None),0x03:(1,'RR A'),0x04:(1,'INC A'),0x05:(2,'INC %s'%d(b1)),
       0x10:(3,None),0x12:(3,None),0x13:(1,'RRC A'),0x14:(1,'DEC A'),0x15:(2,'DEC %s'%d(b1)),
       0x20:(3,None),0x22:(1,'RET'),0x23:(1,'RL A'),0x24:(2,'ADD A,#%02X'%b1),0x25:(2,'ADD A,%s'%d(b1)),
       0x30:(3,None),0x32:(1,'RETI'),0x33:(1,'RLC A'),0x34:(2,'ADDC A,#%02X'%b1),0x35:(2,'ADDC A,%s'%d(b1)),
       0x40:(2,None),0x42:(2,'ORL %s,A'%d(b1)),0x43:(3,'ORL %s,#%02X'%(d(b1),b2)),0x44:(2,'ORL A,#%02X'%b1),0x45:(2,'ORL A,%s'%d(b1)),
       0x50:(2,None),0x52:(2,'ANL %s,A'%d(b1)),0x53:(3,'ANL %s,#%02X'%(d(b1),b2)),0x54:(2,'ANL A,#%02X'%b1),0x55:(2,'ANL A,%s'%d(b1)),
       0x60:(2,None),0x62:(2,'XRL %s,A'%d(b1)),0x63:(3,'XRL %s,#%02X'%(d(b1),b2)),0x64:(2,'XRL A,#%02X'%b1),0x65:(2,'XRL A,%s'%d(b1)),
       0x70:(2,None),0x72:(2,'ORL C,%s'%bit(b1)),0x73:(1,'JMP @A+DPTR'),0x74:(2,'MOV A,#%02X'%b1),0x75:(3,'MOV %s,#%02X'%(d(b1),b2)),
       0x80:(2,None),0x82:(2,'ANL C,%s'%bit(b1)),0x83:(1,'MOVC A,@A+PC'),0x84:(1,'DIV AB'),0x85:(3,'MOV %s,%s'%(d(b2),d(b1))),
       0x90:(3,'MOV DPTR,#%04X'%((b1<<8)|b2)),0x92:(2,'MOV %s,C'%bit(b1)),0x93:(1,'MOVC A,@A+DPTR'),0x94:(2,'SUBB A,#%02X'%b1),0x95:(2,'SUBB A,%s'%d(b1)),
       0xA0:(2,'ORL C,/%s'%bit(b1)),0xA2:(2,'MOV C,%s'%bit(b1)),0xA3:(1,'INC DPTR'),0xA4:(1,'MUL AB'),0xA5:(1,'DB A5'),
       0xB0:(2,'ANL C,/%s'%bit(b1)),0xB2:(2,'CPL %s'%bit(b1)),0xB3:(1,'CPL C'),0xB4:(3,None),0xB5:(3,None),
       0xC0:(2,'PUSH %s'%d(b1)),0xC2:(2,'CLR %s'%bit(b1)),0xC3:(1,'CLR C'),0xC4:(1,'SWAP A'),0xC5:(2,'XCH A,%s'%d(b1)),
       0xD0:(2,'POP %s'%d(b1)),0xD2:(2,'SETB %s'%bit(b1)),0xD3:(1,'SETB C'),0xD4:(1,'DA A'),0xD5:(3,None),
       0xE0:(1,'MOVX A,@DPTR'),0xE2:(1,'MOVX A,@R0'),0xE3:(1,'MOVX A,@R1'),0xE4:(1,'CLR A'),0xE5:(2,'MOV A,%s'%d(b1)),
       0xF0:(1,'MOVX @DPTR,A'),0xF2:(1,'MOVX @R0,A'),0xF3:(1,'MOVX @R1,A'),0xF4:(1,'CPL A'),0xF5:(2,'MOV %s,A'%d(b1))}
    if op in T and T[op][1] is not None:
        l,t=T[op]; kind='ret' if op in(0x22,0x32) else ('ijmp' if op==0x73 else 'op'); return l,t,kind,None
    if op==0x02: t=(b1<<8)|b2; return 3,'LJMP  %04X'%t,'jmp',t
    if op==0x12: t=(b1<<8)|b2; return 3,'LCALL %04X'%t,'call',t
    if op==0x10: t=rel(b2,3); return 3,'JBC %s,%04X'%(bit(b1),t),'cjmp',t
    if op==0x20: t=rel(b2,3); return 3,'JB  %s,%04X'%(bit(b1),t),'cjmp',t
    if op==0x30: t=rel(b2,3); return 3,'JNB %s,%04X'%(bit(b1),t),'cjmp',t
    if op==0x40: t=rel(b1,2); return 2,'JC  %04X'%t,'cjmp',t
    if op==0x50: t=rel(b1,2); return 2,'JNC %04X'%t,'cjmp',t
    if op==0x60: t=rel(b1,2); return 2,'JZ  %04X'%t,'cjmp',t
    if op==0x70: t=rel(b1,2); return 2,'JNZ %04X'%t,'cjmp',t
    if op==0x80: t=rel(b1,2); return 2,'SJMP %04X'%t,'jmp',t
    if op==0xB4: t=rel(b2,3); return 3,'CJNE A,#%02X,%04X'%(b1,t),'cjmp',t
    if op==0xB5: t=rel(b2,3); return 3,'CJNE A,%s,%04X'%(d(b1),t),'cjmp',t
    if op==0xD5: t=rel(b2,3); return 3,'DJNZ %s,%04X'%(d(b1),t),'cjmp',t
    r=rn()
    if hi==0x0 and lo>=6: return 1,'INC %s'%r,'op',None
    if hi==0x1 and lo>=6: return 1,'DEC %s'%r,'op',None
    if hi==0x2 and lo>=6: return 1,'ADD A,%s'%r,'op',None
    if hi==0x3 and lo>=6: return 1,'ADDC A,%s'%r,'op',None
    if hi==0x4 and lo>=6: return 1,'ORL A,%s'%r,'op',None
    if hi==0x5 and lo>=6: return 1,'ANL A,%s'%r,'op',None
    if hi==0x6 and lo>=6: return 1,'XRL A,%s'%r,'op',None
    if hi==0x7 and lo>=6: return 2,'MOV %s,#%02X'%(r,b1),'op',None
    if hi==0x8 and lo>=6: return 2,'MOV %s,%s'%(d(b1),r),'op',None
    if hi==0x9 and lo>=6: return 1,'SUBB A,%s'%r,'op',None
    if hi==0xA and lo>=6: return 2,'MOV %s,%s'%(r,d(b1)),'op',None
    if hi==0xB and lo>=6: t=rel(b2,3); return 3,'CJNE %s,#%02X,%04X'%(r,b1,t),'cjmp',t
    if hi==0xC and lo>=6: return 1,'XCH A,%s'%r,'op',None
    if hi==0xD and lo>=8: t=rel(b1,2); return 2,'DJNZ %s,%04X'%(r,t),'cjmp',t
    if hi==0xD and lo in(6,7): return 1,'XCHD A,%s'%r,'op',None
    if hi==0xE and lo>=6: return 1,'MOV A,%s'%r,'op',None
    if hi==0xF and lo>=6: return 1,'MOV %s,A'%r,'op',None
    return 1,'DB %02X'%op,'op',None

class Img:
    def __init__(s,path):
        s.raw=open(path,'rb').read()
    def mem(s,bank):
        """64K cpu view for bank 0..2"""
        return s.raw[0:0x8000]+s.raw[0x8000*(bank+1):0x8000*(bank+2)]
def dis(mem,start,end,out=sys.stdout):
    pc=start
    while pc<end:
        l,t,k,tg=decode(mem,pc)
        out.write('%04X: %-9s %s\n'%(pc,mem[pc:pc+l].hex(),t))
        pc+=l
if __name__=='__main__':
    im=Img(sys.argv[1]); bank=int(sys.argv[2]); s=int(sys.argv[3],16); e=int(sys.argv[4],16)
    dis(im.mem(bank),s,e)
