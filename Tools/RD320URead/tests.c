#include "Probe.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void seal(uint8_t *p) {
    unsigned size=2+(p[1]&127);
    uint8_t sum=0x50;
    for (unsigned i=0; i<size; ++i) sum^=p[i];
    p[size]=sum;
}

typedef struct {
    int checks, writes, reads, loseAt;
    bool failWrite, failRead, badOffset, badOp, badCapsChecksum, endless, nullEnd;
    size_t offset;
    const char *caps;
    uint8_t vcp[11];
} Mock;

static bool same(void *p) {
    Mock *m=p;
    return ++m->checks!=m->loseAt;
}

static bool sendQuery(void *p, const Packet *q) {
    Mock *m=p;
    assert(allowedPacket(q));
    assert(m->writes==m->reads);
    switch (++m->writes) {
    case 1: assert(!memcmp(q->bytes,"\x82\x01\x60\xdc",4)); break;
    case 2: assert(!memcmp(q->bytes,"\x82\x01\xe4\x58",4)); break;
    default:
        assert(q->length==5 && q->response==38);
        assert(q->bytes[0]==0x83 && q->bytes[1]==0xf3);
        assert((size_t)(q->bytes[2]*256+q->bytes[3])==m->offset);
        assert(q->bytes[4]==(0x4f^q->bytes[2]^q->bytes[3]));
        break;
    }
    if (m->writes<=2) assert(q->length==4 && q->response==11);
    return !m->failWrite;
}

static bool readReply(void *p, uint8_t *out, size_t n) {
    Mock *m=p;
    assert(++m->reads==m->writes);
    if (m->failRead) return false;
    if (m->reads==1) {
        uint8_t body[]={0x6e,0x88,2,0,0x60,0,0,0x12,0,0x0f};
        memcpy(out,body,sizeof body);
        seal(out);
    } else if (m->reads==2) {
        assert(n==11);
        memcpy(out,m->vcp,n);
    } else {
        assert(n==38);
        size_t count=m->endless ? 32 : strlen(m->caps)-m->offset;
        if (count>32) count=32;
        out[0]=0x6e; out[1]=0x83+count; out[2]=m->badOp ? 0xe2 : 0xe3;
        out[3]=m->offset>>8; out[4]=m->offset+m->badOffset;
        if (m->endless) memset(out+5,'A',count);
        else memcpy(out+5,m->caps+m->offset,count);
        m->offset+=count;
        if (m->nullEnd && count<32) out[1]++;
        seal(out);
        if (m->badCapsChecksum) out[5+count]^=1;
    }
    return true;
}

static Mock fixture(const char *caps) {
    Mock m={.caps=caps,.vcp={0x6e,0x88,2,0,0xe4,0,0,4,0,3}};
    seal(m.vcp);
    return m;
}
static Result run(Mock *m) {
    Reader r={m,same,sendQuery,readReply};
    return probe(boundExchange,&r);
}

static void checkEDID(void) {
    uint8_t raw[256]={0,255,255,255,255,255,255,0,0x09,0xd1};
    raw[57]=0xfc;
    memcpy(raw+59,"BenQ RD320U\n ",13);
    for (size_t i=0;i<127;i++) raw[127]-=raw[i];
    assert(targetEDID(raw,128));
    for (size_t n=0;n<128;n++) assert(!targetEDID(raw,n));
    for (size_t i=0;i<128;i++) {
        raw[i]^=1;
        assert(!targetEDID(raw,128));
        raw[i]^=1;
    }
    raw[8]++; raw[127]--;
    assert(!targetEDID(raw,128));
    raw[8]--; raw[127]++;
    raw[69]++; raw[127]--;
    assert(!targetEDID(raw,128));
    raw[69]--; raw[127]++;
    raw[70]='A'; raw[127]-='A'-'\n';
    assert(!targetEDID(raw,128));
    raw[70]='\n'; raw[127]+='A'-'\n';
    raw[126]=1; raw[127]--;
    assert(targetEDID(raw,256) && !targetEDID(raw,128));
    raw[200]=1;
    assert(!targetEDID(raw,256));
}

typedef struct {
    Query candidate;
    uint16_t current[5], maximum[5];
    int writes, reads, checks, loseAt, faultAt;
    enum { CORRUPT, WRONG_ECHO, REJECT, EMPTY, FAIL_SEND, FAIL_READ } fault;
} CrossMock;

static const uint8_t expected[5][4]={
    {0x82,1,0xe4,0x58}, {0x82,1,0x10,0xac}, {0x82,1,0xe4,0x58},
    {0x82,1,0x60,0xdc}, {0x82,1,0xe4,0x58}
};

static const uint8_t *wire(const CrossMock *m, int i) {
    static const uint8_t b[]={0x82,1,0x6b,0xd7}, f[]={0x82,1,0x6f,0xd3};
    if (i%2==0 && m->candidate==VCP_6B) return b;
    if (i%2==0 && m->candidate==VCP_6F) return f;
    return expected[i];
}

static bool crossSame(void *ctx) {
    CrossMock *m=ctx;
    return ++m->checks!=m->loseAt;
}
static bool crossSend(void *ctx, const Packet *p) {
    CrossMock *m=ctx;
    assert(m->writes==m->reads && m->writes<5);
    assert(p->length==4 && p->response==11 && allowedPacket(p));
    assert(!memcmp(p->bytes,wire(m,m->writes),4));
    ++m->writes;
    return m->faultAt!=m->writes || m->fault!=FAIL_SEND;
}
static bool crossRead(void *ctx, uint8_t *out, size_t n) {
    CrossMock *m=ctx;
    assert(n==11 && m->reads+1==m->writes);
    int i=m->reads++;
    bool fault=m->faultAt==i+1;
    uint8_t body[]={0x6e,0x88,2,0,wire(m,i)[2],0,
                    m->maximum[i]>>8,m->maximum[i]&255,m->current[i]>>8,m->current[i]&255};
    memcpy(out,body,sizeof body);
    if (fault) {
        if (m->fault==FAIL_READ) return false;
        if (m->fault==WRONG_ECHO) out[4]=wire(m,i ? i-1 : 1)[2];
        if (m->fault==REJECT) out[3]=1;
        if (m->fault==EMPTY) out[1]=0x80;
    }
    seal(out);
    if (fault && m->fault==CORRUPT) out[10]^=1;
    return true;
}
static CrossResult simulate(CrossMock *m) {
    Reader reader={m,crossSame,crossSend,crossRead};
    return crossCheck(boundExchange,&reader,m->candidate);
}
static void checkCross(Query candidate) {
    const CrossMock baseline={.candidate=candidate,.current={19,70,70,19,19},.maximum={19,100,100,19,19}};
    CrossMock m=baseline;
    CrossResult r=simulate(&m);
    assert(m.writes==5 && m.reads==5 && m.checks==15);
    assert(r.current==FOLLOWS_PREVIOUS && r.maximum==FOLLOWS_PREVIOUS);
    for (int i=0;i<5;i++) {
        assert(r.samples[i].status==OK && r.samples[i].current==m.current[i]);
        assert(r.samples[i].maximum==m.maximum[i]);
    }
    m=baseline;
    m.current[2]=19;
    r=simulate(&m);
    assert(r.current==STABLE && r.maximum==FOLLOWS_PREVIOUS);
    m=baseline;
    m.current[1]=19;
    m.maximum[2]=19;
    r=simulate(&m);
    assert(r.current==NO_CONTRAST && r.maximum==STABLE);
    m=baseline;
    m.current[4]=0x1013;
    m.maximum[2]=0x0164;
    r=simulate(&m);
    assert(r.current==VARIED && r.maximum==VARIED);
    m=baseline;
    m.current[0]=3;
    m.current[2]=19;
    m.maximum[1]=19;
    r=simulate(&m);
    assert(r.current==VARIED && r.maximum==NO_CONTRAST);
    m=baseline;
    m.current[0]=0; m.maximum[0]=0x3201; m.current[1]=m.current[2]=100;
    r=simulate(&m);
    assert(r.current==FOLLOWS_PREVIOUS && r.maximum==FOLLOWS_PREVIOUS);
    printf("PASS 0x%02X wire sequence, V025 carryover, stable, equal references, mixed 16-bit fields\n",wire(&m,0)[2]);
    const Status errors[]={INVALID,INVALID,UNSUPPORTED,NO_REPLY,IO_ERROR,IO_ERROR};
    const ReplyIssue reasons[]={BAD_CHECKSUM,WRONG_CONTROL,ISSUE_NONE,ISSUE_NONE,ISSUE_NONE,ISSUE_NONE};
    for (int i=1;i<=5;i++) for (int f=CORRUPT;f<=FAIL_READ;f++) {
        m=baseline;
        m.faultAt=i; m.fault=f;
        r=simulate(&m);
        assert(m.writes==i && m.reads==i-(f==FAIL_SEND));
        assert(r.current==INCOMPLETE && r.maximum==INCOMPLETE);
        for (int j=0;j<5;j++) {
            Value v=r.samples[j];
            assert(v.status==(j<i-1 ? OK : j==i-1 ? errors[f] : NOT_RUN));
            assert(v.issue==(j==i-1 ? reasons[f] : ISSUE_NONE));
            if (v.issue==WRONG_CONTROL) assert(v.echoed==wire(&m,j ? j-1 : 1)[2]);
            if (j>=i-1) assert(!v.current && !v.maximum);
        }
    }
    for (int i=1;i<=15;i++) {
        m=baseline; m.loseAt=i;
        r=simulate(&m);
        assert(r.current==INCOMPLETE && r.maximum==INCOMPLETE);
        assert(m.checks==i && m.writes==(i+1)/3 && m.reads==i/3);
        for (int j=0;j<5;j++) {
            assert(r.samples[j].status==(j==(i-1)/3 ? CHANGED : NOT_RUN));
            assert(!r.samples[j].current && !r.samples[j].maximum);
        }
    }
    assert(!requestPacket(BRIGHTNESS,1,&(Packet){0}));
    puts("PASS 30 fault positions including stale VCP echoes and 15 target changes, no retries");
}

typedef struct { uint8_t data[11]; size_t n; int calls; } RawReply;

static Status firstReply(void *ctx, Query q, size_t offset, uint8_t *out, size_t *n) {
    RawReply *m=ctx;
    ++m->calls;
    assert(m->calls==1 && q==UPSTREAM && offset==0);
    memcpy(out,m->data,sizeof m->data);
    *n=m->n;
    return OK;
}

static Value expectInvalid(RawReply m, ReplyIssue issue, const char *label) {
    CrossResult r=crossCheck(firstReply,&m,UPSTREAM);
    Value v=r.samples[0];
    assert(m.calls==1 && r.current==INCOMPLETE && r.maximum==INCOMPLETE);
    assert(v.status==INVALID && v.issue==issue && !strcmp(issueName(v.issue),label));
    assert(v.bufferLength==m.n && !v.current && !v.maximum);
    if (issue!=BAD_TYPE) assert(!v.rejectedFeatureType);
    for (int i=1;i<CROSS_COUNT;++i)
        assert(r.samples[i].status==NOT_RUN && r.samples[i].issue==ISSUE_NONE);
    return v;
}

static void expectHidden(RawReply m, Status status, ReplyIssue reason) {
    E4Observation o=observeE4(firstReply,&m);
    assert(m.calls==1 && o.result.status==status && o.result.issue==reason);
    assert(!o.observedCurrent && !o.observedMaximum && !o.featureType);
    assert(!o.result.current && !o.result.maximum);
}

static void checkObservation(void) {
    RawReply m={.data={0x6e,0x88,2,0,0xe4,0x2c,0xab,0xcd,0x12,0x34},.n=11};
    seal(m.data);
    assert(expectInvalid(m,BAD_TYPE,"featureType").rejectedFeatureType==0x2c);
    m.data[10]^=1;
    expectHidden(m,INVALID,BAD_CHECKSUM);
    seal(m.data);
    m.n=10; expectHidden(m,INVALID,BODY_LENGTH);
    m.n=11; m.data[4]=0x60; seal(m.data);
    expectHidden(m,INVALID,WRONG_CONTROL);
    m.data[4]=0xe4; m.data[3]=1; seal(m.data);
    expectHidden(m,UNSUPPORTED,ISSUE_NONE);
    m.data[3]=2; seal(m.data);
    expectHidden(m,INVALID,BAD_RESULT);
    m.data[3]=0;
    for (int type=0;type<256;++type) {
        m.calls=0; m.data[5]=type; seal(m.data);
        E4Observation o=observeE4(firstReply,&m);
        assert(m.calls==1 && o.featureType==type);
        assert(o.observedMaximum==0xabcd && o.observedCurrent==0x1234);
        if (type>1) {
            assert(o.result.status==INVALID && o.result.issue==BAD_TYPE);
            assert(o.result.rejectedFeatureType==type && !o.result.current && !o.result.maximum);
        } else {
            assert(o.result.status==OK && o.result.current==0x1234 && o.result.maximum==0xabcd);
        }
    }
    for (int i=0;i<=3;++i) {
        CrossMock mock={.loseAt=i,.current={3},.maximum={4}};
        Reader r={&mock,crossSame,crossSend,crossRead};
        E4Observation o=observeE4(boundExchange,&r);
        assert(mock.checks==(i ? i : 3) && mock.writes==(i!=1) && mock.reads==(!i || i==3));
        assert(o.result.status==(i ? CHANGED : OK));
        assert(o.observedCurrent==(i ? 0 : 3) && o.observedMaximum==(i ? 0 : 4));
    }
    puts("PASS single E4 observation, 0x2C rejected, field isolation and identity loss");
}

static void checkDiagnostics(void) {
    RawReply m={.n=11};
    expectInvalid(m,ALL_ZERO,"allZero");
    memset(m.data,255,sizeof m.data);
    expectInvalid(m,ALL_FF,"allFF");
    m.data[8]=0;
    expectInvalid(m,BAD_SOURCE,"sourceAddress");
    const RawReply base={.data={0x6e,0x88,2,0,0xe4,0,0,19,0,19},.n=11};
    m=base;
    m.n=0;
    expectInvalid(m,EMPTY_BUFFER,"emptyBuffer");
    for (size_t i=1;i<11;i++) {
        m.n=i;
        if (i<3) expectInvalid(m,BUFFER_LENGTH,"bufferLength");
        else assert(expectInvalid(m,BODY_LENGTH,"bodyLength").bodyLength==8);
    }
    m.n=12;
    expectInvalid(m,BUFFER_LENGTH,"bufferLength");
    m.n=SIZE_MAX;
    expectInvalid(m,BUFFER_LENGTH,"bufferLength");
    m=base;
    m.data[1]=8;
    expectInvalid(m,LENGTH_FLAG,"lengthFlag");
    for (int body=1;body<=127;body++) {
        if (body==8) continue;
        m.data[1]=0x80|body;
        assert(expectInvalid(m,BODY_LENGTH,"bodyLength").bodyLength==body);
    }
    m=base; m.data[4]=0x60; seal(m.data);
    assert(expectInvalid(m,WRONG_CONTROL,"controlMismatch").echoed==0x60);
    m.data[10]^=1;
    assert(!expectInvalid(m,BAD_CHECKSUM,"checksum").echoed);
    m=base; m.data[2]=1; seal(m.data);
    expectInvalid(m,BAD_OPCODE,"replyOpcode");
    m=base; m.data[3]=2; seal(m.data);
    expectInvalid(m,BAD_RESULT,"resultCode");
    for (int type=0;type<=1;++type) {
        Mock valid=fixture("(vcp(60 E4))");
        valid.vcp[5]=type;
        seal(valid.vcp);
        Value v=run(&valid).upstream;
        assert(v.status==OK && v.current==3 && v.maximum==4 && !v.rejectedFeatureType);
    }
    for (int type=2;type<=255;++type) {
        m=base; m.data[5]=type; seal(m.data);
        assert(expectInvalid(m,BAD_TYPE,"featureType").rejectedFeatureType==type);
    }
    m.data[10]^=1;
    expectInvalid(m,BAD_CHECKSUM,"checksum");
    m.data[4]=0x60; seal(m.data);
    expectInvalid(m,WRONG_CONTROL,"controlMismatch");
    m.data[4]=0xe4; m.data[3]=2; seal(m.data);
    expectInvalid(m,BAD_RESULT,"resultCode");
    m.data[3]=1; seal(m.data);
    Value unsupported=crossCheck(firstReply,&m,UPSTREAM).samples[0];
    assert(unsupported.status==UNSUPPORTED && !unsupported.rejectedFeatureType);
    puts("PASS all 256 feature types and earlier rejection precedence");
    m=base; m.n=3; m.data[1]=0x80; seal(m.data);
    CrossResult null=crossCheck(firstReply,&m,UPSTREAM);
    assert(null.samples[0].status==NO_REPLY && null.samples[0].issue==ISSUE_NONE);
    m.calls=0; m.data[2]^=1;
    expectInvalid(m,BAD_CHECKSUM,"checksum");
    Mock original=fixture("(vcp(60))");
    memset(original.vcp,0,sizeof original.vcp);
    Result old=run(&original);
    assert(old.upstream.status==INVALID && old.upstream.issue==ALL_ZERO && old.caps.status==OK);
    puts("PASS invalidReply details, declared lengths, blank buffers, error priority and null distinction");
}

int main(void) {
    checkObservation();
    checkDiagnostics();
    checkCross(UPSTREAM);
    checkCross(VCP_6B);
    checkCross(VCP_6F);
    CrossMock invalid={.candidate=CAPABILITIES};
    assert(simulate(&invalid).current==INCOMPLETE && !invalid.writes && !invalid.checks);
    assert(!requestPacket(VCP_6B,1,&(Packet){0}) && !requestPacket(VCP_6F,1,&(Packet){0}));
    checkEDID();
    Packet packet;
    for (int q=0;q<256;q++) {
        bool allowed=requestPacket((Query)q,0,&packet);
        assert(allowed==(q<=5));
        if (allowed) assert(packet.bytes[1]==(q==2 ? 0xf3 : 1));
    }
    for (int code=0; code<256; ++code) {
        Packet arbitrary={{0x82,1,code,0xbc^code},4,11};
        assert(allowedPacket(&arbitrary)==(code==0xe4 || code==0x60 || code==0x10 || code==0x6b || code==0x6f));
        arbitrary.bytes[1]=3;
        arbitrary.bytes[3]^=2;
        assert(!allowedPacket(&arbitrary));
    }
    for (int off=0;off<=CAP_LIMIT;++off) {
        assert(requestPacket(CAPABILITIES,off,&packet) && allowedPacket(&packet));
        packet.bytes[4]^=1;
        assert(!allowedPacket(&packet));
    }
    assert(!requestPacket(INPUT,1,&packet) && !requestPacket(UPSTREAM,1,&packet));
    assert(!requestPacket(CAPABILITIES,2049,&packet));
    puts("PASS EDID identity, checksum, fixed query allowlist");
    const char *caps="(prot(monitor)type(LCD)model(RD320U)vcp(10 60(0F 11) E4(02 03 04) DF))";
    Mock m=fixture(caps);
    Result r=run(&m);
    assert(r.input.status==OK && r.input.current==15);
    assert(r.upstream.status==OK && r.upstream.current==3 && r.upstream.maximum==4);
    assert(r.caps.status==OK && r.caps.listed && r.caps.typeB && r.caps.typeC && r.caps.automatic);
    assert(m.writes==6 && m.reads==6);
    m=fixture("(vcp(60(6B 6F) D6)vendor(vcp(6B 6F)))");
    r=run(&m);
    assert(r.caps.status==OK && !r.caps.listed6B && !r.caps.listed6F);
    m=fixture("(vcp(6b(01 02) 60 6F))");
    r=run(&m);
    assert(r.caps.status==OK && r.caps.listed6B && r.caps.listed6F && !r.caps.listed);
    m=fixture("(vcp(6F(6B)))");
    r=run(&m);
    assert(r.caps.status==OK && !r.caps.listed6B && r.caps.listed6F);
    m=fixture("(vcp(6b 6f ZZ))");
    r=run(&m);
    assert(r.caps.status==INVALID && !r.caps.listed6B && !r.caps.listed6F);
    m=fixture("(vcp(60(E4 02) D6)vendor(vcp(E4)))");
    r=run(&m);
    assert(r.caps.status==OK && !r.caps.listed && r.upstream.status==OK);
    m=fixture("(vcp(e4(03 04)))"); m.nullEnd=true;
    r=run(&m);
    assert(r.caps.status==OK && !r.caps.typeB && r.caps.typeC && m.reads==3);
    m=fixture("(vcp(E4))"); m.vcp[3]=1; seal(m.vcp);
    r=run(&m);
    assert(r.upstream.status==UNSUPPORTED && r.caps.listed && !r.caps.typeB);
    m=fixture("(model(X))"); m.vcp[1]=0x80; seal(m.vcp);
    r=run(&m);
    assert(r.upstream.status==NO_REPLY && !r.caps.hasVCP);
    for (int i=0;i<11;i++) {
        m=fixture(caps); m.vcp[i]^=1;
        assert(run(&m).upstream.status==INVALID);
    }
    for (int i=0;i<=5;i++) {
        m=fixture(caps); m.vcp[i]=i==1 ? 0x87 : 0x7f;
        seal(m.vcp);
        assert(run(&m).upstream.status==INVALID);
    }
    puts("PASS fixed replies, null, unsupported, wrong echo, checksum, independent evidence");
    const char *bad[]={"","(vcp(E4","(vcp(E4(02 03))","(vcp(E4(0)))","(vcp(E4 E4))",
        "(vcp(E4))junk","(vcp(60)vcp(E4))","(vcp(EE4))","(vcp(E4(02 xx)))","(vcp(E4\x01))"};
    for(size_t i=0;i<sizeof bad/sizeof bad[0];i++) {
        m=fixture(bad[i]);r=run(&m);
        assert(r.caps.status==INVALID && !r.caps.listed);
    }
    m=fixture(caps);m.badOffset=true;assert(run(&m).caps.status==INVALID);
    m=fixture(caps);m.badOp=true;assert(run(&m).caps.status==INVALID);
    m=fixture(caps);m.badCapsChecksum=true;assert(run(&m).caps.status==INVALID);
    m=fixture(caps);m.endless=true;assert(run(&m).caps.status==LIMIT && m.reads==67);
    puts("PASS bounded paging, malformed lists, offset and opcode checks");
    for(int i=1;i<=18;i++) {
        m=fixture(caps);m.loseAt=i;
        r=run(&m);
        assert(r.input.status==CHANGED || r.upstream.status==CHANGED || r.caps.status==CHANGED);
        assert(m.checks==i && m.writes==(i+1)/3 && m.reads==i/3);
    }
    m=fixture(caps);m.failWrite=true;
    assert(run(&m).input.status==IO_ERROR && m.writes==1 && !m.reads);
    m=fixture(caps);m.failRead=true;
    assert(run(&m).input.status==IO_ERROR && m.reads==1);
    puts("PASS target changed, transport failures, no retries");
}
