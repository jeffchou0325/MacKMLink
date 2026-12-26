#include "Probe.h"
#include <string.h>
#include <strings.h>

const char *statusName(Status s) {
    switch (s) {
    case OK: return "ok";
    case NOT_RUN: return "notQueried";
    case UNSUPPORTED: return "unsupported";
    case NO_REPLY: return "nullReply";
    case INVALID: return "invalidReply";
    case IO_ERROR: return "transportError";
    case CHANGED: return "targetChanged";
    case LIMIT: return "capabilityLimit";
    }
    return "unknown";
}

bool targetEDID(const uint8_t *p, size_t n) {
    static const uint8_t header[] = {0,255,255,255,255,255,255,0,0x09,0xd1}; // BNQ
    if (!p || n < 128 || n != 128u*(1u+p[126]) || memcmp(p,header,sizeof header)) return false;
    for (size_t i=0; i<n; i+=128) {
        uint8_t sum=0;
        for (size_t j=0; j<128; ++j) sum+=p[i+j];
        if (sum) return false;
    }
    bool found=false;
    for (size_t i=54; i<=108; i+=18) {
        if (memcmp(p+i,"\0\0\0\xfc\0",5)) continue;
        if (found) return false;
        const uint8_t *name=p+i+5;
        size_t length=13;
        while (length && (name[length-1]==' ' || name[length-1]=='\n' || !name[length-1])) --length;
        if (!((length==11 && !memcmp(name,"BenQ RD320U",11)) ||
              (length==6 && !memcmp(name,"RD320U",6)))) return false;
        found=true;
    }
    return found;
}

static uint8_t checksum(const uint8_t *p, size_t n, uint8_t seed) {
    while (n--) seed^=*p++;
    return seed;
}

static uint8_t feature(Query q) {
    switch (q) {
    case INPUT: return 0x60;
    case UPSTREAM: return 0xe4;
    case BRIGHTNESS: return 0x10;
    case VCP_6B: return 0x6b;
    case VCP_6F: return 0x6f;
    default: return 0;
    }
}

// 0x51 is supplied separately as the IOAV subaddress. No caller-supplied payload.
bool requestPacket(Query q, size_t offset, Packet *out) {
    if (!out || offset>CAP_LIMIT) return false;
    switch (q) {
    case INPUT: case UPSTREAM: case BRIGHTNESS: case VCP_6B: case VCP_6F:
        if (offset) return false;
        *out=(Packet){{0x82,0x01,feature(q)},4,11};
        break;
    case CAPABILITIES:
        *out=(Packet){{0x83,0xf3,offset>>8,offset&255},5,REPLY_MAX};
        break;
    default: return false;
    }
    out->bytes[out->length-1]=checksum(out->bytes,out->length-1,0x6e^0x51);
    return true;
}

// Recheck the wire format at the hardware boundary independently of the builder.
bool allowedPacket(const Packet *p) {
    if (p->length==4 && p->response==11)
        return !memcmp(p->bytes,"\x82\x01\x10\xac",4) ||
               !memcmp(p->bytes,"\x82\x01\x60\xdc",4) ||
               !memcmp(p->bytes,"\x82\x01\x6b\xd7",4) ||
               !memcmp(p->bytes,"\x82\x01\x6f\xd3",4) ||
               !memcmp(p->bytes,"\x82\x01\xe4\x58",4);
    return p->length==5 && p->response==REPLY_MAX &&
           p->bytes[0]==0x83 && p->bytes[1]==0xf3 &&
           (p->bytes[2]*256+p->bytes[3])<=CAP_LIMIT &&
           p->bytes[4]==(0x4f^p->bytes[2]^p->bytes[3]);
}

const char *issueName(ReplyIssue issue) {
    switch (issue) {
    case ISSUE_NONE: return "none";
    case EMPTY_BUFFER: return "emptyBuffer";
    case ALL_ZERO: return "allZero";
    case ALL_FF: return "allFF";
    case BUFFER_LENGTH: return "bufferLength";
    case BAD_SOURCE: return "sourceAddress";
    case LENGTH_FLAG: return "lengthFlag";
    case BODY_LENGTH: return "bodyLength";
    case BAD_CHECKSUM: return "checksum";
    case BAD_OPCODE: return "replyOpcode";
    case WRONG_CONTROL: return "controlMismatch";
    case BAD_RESULT: return "resultCode";
    case BAD_TYPE: return "featureType";
    case INVALID_EXCHANGE: return "invalidExchange";
    }
    return "unknown";
}

static Status invalid(Value *v, ReplyIssue issue) {
    if (v) v->issue=issue;
    return INVALID;
}

// IOAV supplies a fixed buffer capacity, not a measured on-wire byte count.
// Null replies are valid three-byte frames, possibly padded to that capacity.
static Status receive(Exchange exchange, void *ctx, Query q, size_t offset,
                      uint8_t *buf, size_t *length, Value *detail) {
    size_t n=0;
    Status status=exchange(ctx,q,offset,buf,&n);
    if (status==INVALID) return invalid(detail,INVALID_EXCHANGE);
    if (status!=OK) return status;
    if (detail) detail->bufferLength=n;
    if (!n) return invalid(detail,EMPTY_BUFFER);
    if (n<3 || n>(q==CAPABILITIES ? REPLY_MAX : 11))
        return invalid(detail,BUFFER_LENGTH);
    if (buf[0]==0 || buf[0]==0xff) {
        size_t i=1;
        while (i<n && buf[i]==buf[0]) ++i;
        if (i==n) return invalid(detail,buf[0] ? ALL_FF : ALL_ZERO);
    }
    if (buf[0]!=0x6e) return invalid(detail,BAD_SOURCE);
    if (!(buf[1]&0x80)) return invalid(detail,LENGTH_FLAG);
    size_t body=buf[1]&0x7f;
    if (detail) detail->bodyLength=(uint8_t)body;
    if (body+3>n || (q!=CAPABILITIES && body!=0 && body!=8))
        return invalid(detail,BODY_LENGTH);
    if (checksum(buf,body+3,0x50)) return invalid(detail,BAD_CHECKSUM);
    *length=body;
    return body ? OK : NO_REPLY;
}

static Value value(Exchange exchange, void *ctx, Query q, E4Observation *observation) {
    uint8_t buf[REPLY_MAX]={0};
    size_t len=0;
    Value v={0};
    v.status=receive(exchange,ctx,q,0,buf,&len,&v);
    if (v.status!=OK) return v;
    if (buf[2]!=2) v.status=invalid(&v,BAD_OPCODE);
    else if (buf[4]!=feature(q)) {
        v.echoed=buf[4];
        v.status=invalid(&v,WRONG_CONTROL);
    } else if (buf[3]==1) v.status=UNSUPPORTED;
    else if (buf[3]!=0) v.status=invalid(&v,BAD_RESULT);
    else {
        uint16_t maximum=(buf[6]<<8)|buf[7], current=(buf[8]<<8)|buf[9];
        if (observation && q==UPSTREAM) {
            observation->featureType=buf[5];
            observation->observedMaximum=maximum;
            observation->observedCurrent=current;
        }
        if (buf[5]>1) {
            v.rejectedFeatureType=buf[5];
            v.status=invalid(&v,BAD_TYPE);
        } else {
            v.current=current;
            v.maximum=maximum;
        }
    }
    return v;
}

E4Observation observeE4(Exchange exchange, void *ctx) {
    E4Observation o={0};
    o.result=value(exchange,ctx,UPSTREAM,&o);
    return o;
}

static int hex(char c) {
    if ('0'<=c && c<='9') return c-'0';
    if ('A'<=c && c<='F') return c-'A'+10;
    if ('a'<=c && c<='f') return c-'a'+10;
    return -1;
}
static int byteAt(const char **s) {
    const char *p=*s;
    if (hex(*p)<0 || hex(p[1])<0) return -1;
    *s+=2;
    return hex(*p)*16+hex(p[1]);
}
static void spaces(const char **s) { while (**s==' ') ++*s; }

// Parse only direct feature codes inside vcp(...), never a value of another feature.
static bool parseVCP(const char **cursor, Features *f) {
    const char *s=*cursor;
    for (;;) {
        spaces(&s);
        if (*s==')') { *cursor=s+1; return true; }
        int code=byteAt(&s);
        if (code<0 || (*s!=' ' && *s!=')' && *s!='(')) return false;
        if (code==0x6b) f->listed6B=true;
        if (code==0x6f) f->listed6F=true;
        if (code==0xe4) {
            if (f->listed) return false;
            f->listed=true;
        }
        spaces(&s);
        if (*s!='(') continue;
        ++s;
        for (;;) {
            spaces(&s);
            if (*s==')') { ++s; break; }
            int v=byteAt(&s);
            if (v<0 || (*s!=' ' && *s!=')')) return false;
            if (code==0xe4) {
                f->typeB |= v==2;
                f->typeC |= v==3;
                f->automatic |= v==4;
            }
        }
    }
}

static Features parseCaps(const char *s) {
    Features f={.status=OK};
    const Features bad={.status=INVALID};
    spaces(&s);
    if (*s++!='(') return bad;
    for (;;) {
        spaces(&s);
        if (*s==')') { ++s; spaces(&s); return *s ? bad : f; }
        const char *tag=s;
        while (*s && *s!='(' && *s!=')' && *s!=' ') ++s;
        size_t n=s-tag;
        spaces(&s);
        if (!n || *s++!='(') return bad;
        if (n==3 && !strncasecmp(tag,"vcp",3)) {
            if (f.hasVCP || !parseVCP(&s,&f)) return bad;
            f.hasVCP=true;
        } else {
            int depth=1;
            while (*s && depth) {
                if (*s=='(') ++depth;
                if (*s==')') --depth;
                ++s;
            }
            if (depth) return bad;
        }
    }
}

Features capabilities(Exchange exchange, void *ctx) {
    char text[CAP_LIMIT+1]={0};
    size_t off=0;
    for (int page=0; page<65; ++page) {
        uint8_t buf[REPLY_MAX]={0};
        size_t len=0;
        Status st=receive(exchange,ctx,CAPABILITIES,off,buf,&len,NULL);
        if (st!=OK) return (Features){.status=st};
        if (len<3 || buf[2]!=0xe3 || (size_t)((buf[3]<<8)|buf[4])!=off)
            return (Features){.status=INVALID};
        if (len==3) return parseCaps(text);
        for (size_t i=0; i<len-3; ++i) {
            uint8_t c=buf[5+i];
            if (!c && i==len-4) return parseCaps(text);
            if (c<32 || c>126) return (Features){.status=INVALID};
            if (off>=CAP_LIMIT) return (Features){.status=LIMIT};
            text[off++]=(char)c;
        }
    }
    return (Features){.status=LIMIT};
}

Result probe(Exchange exchange, void *ctx) {
    Result r={.input.status=NOT_RUN,.upstream.status=NOT_RUN,.caps.status=NOT_RUN};
    r.input=value(exchange,ctx,INPUT,NULL);
    if (r.input.status!=OK && r.input.status!=UNSUPPORTED) return r;
    r.upstream=value(exchange,ctx,UPSTREAM,NULL);
    if (r.upstream.status==CHANGED || r.upstream.status==IO_ERROR) return r;
    r.caps=capabilities(exchange,ctx);
    return r;
}

Status boundExchange(void *ctx, Query q, size_t offset, uint8_t *out, size_t *n) {
    Reader *r=ctx;
    Packet packet;
    *n=0;
    if (!requestPacket(q,offset,&packet)) return INVALID;
    if (!r->sameTarget(r->context)) return CHANGED;
    if (!r->sendQuery(r->context,&packet)) return IO_ERROR;
    if (!r->sameTarget(r->context)) return CHANGED;
    if (!r->readReply(r->context,out,packet.response)) return IO_ERROR;
    if (!r->sameTarget(r->context)) return CHANGED;
    *n=packet.response;
    return OK;
}

const char *patternName(Pattern p) {
    switch (p) {
    case NO_CONTRAST: return "equalReferences";
    case STABLE: return "stable";
    case FOLLOWS_PREVIOUS: return "matchesBothPredecessors";
    case VARIED: return "otherVariation";
    case INCOMPLETE: return "incomplete";
    }
    return "unknown";
}

// The initial sample has no known predecessor. It is a baseline only.
static Pattern compareField(const uint16_t v[CROSS_COUNT]) {
    if (v[1]==v[3]) return NO_CONTRAST;
    if (v[2]==v[1] && v[4]==v[3]) return FOLLOWS_PREVIOUS;
    if (v[0]==v[2] && v[2]==v[4]) return STABLE;
    return VARIED;
}

CrossResult crossCheck(Exchange exchange, void *ctx, Query candidate) {
    const Query order[CROSS_COUNT]={candidate,BRIGHTNESS,candidate,INPUT,candidate};
    CrossResult r={.current=INCOMPLETE,.maximum=INCOMPLETE};
    uint16_t current[CROSS_COUNT], maximum[CROSS_COUNT];
    for (int i=0;i<CROSS_COUNT;i++) r.samples[i].status=NOT_RUN;
    if (candidate!=UPSTREAM && candidate!=VCP_6B && candidate!=VCP_6F) return r;
    for (int i=0;i<CROSS_COUNT;i++) {
        Value v=value(exchange,ctx,order[i],NULL);
        if (v.status==CHANGED) {
            for (int j=0;j<i;j++) r.samples[j]=(Value){.status=NOT_RUN};
        }
        r.samples[i]=v;
        if (v.status!=OK) return r;
        current[i]=v.current;
        maximum[i]=v.maximum;
    }
    r.current=compareField(current);
    r.maximum=compareField(maximum);
    return r;
}
