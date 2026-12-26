#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { CHUNK = 32, CAP_LIMIT = 2048, REPLY_MAX = CHUNK + 6 };
typedef enum { INPUT, UPSTREAM, CAPABILITIES, BRIGHTNESS, VCP_6B, VCP_6F } Query;
typedef enum { OK, NOT_RUN, UNSUPPORTED, NO_REPLY, INVALID, IO_ERROR, CHANGED, LIMIT } Status;
typedef struct { uint8_t bytes[5]; size_t length, response; } Packet;
typedef enum {
    ISSUE_NONE, EMPTY_BUFFER, ALL_ZERO, ALL_FF, BUFFER_LENGTH, BAD_SOURCE,
    LENGTH_FLAG, BODY_LENGTH, BAD_CHECKSUM, BAD_OPCODE, WRONG_CONTROL,
    BAD_RESULT, BAD_TYPE, INVALID_EXCHANGE
} ReplyIssue;
typedef struct {
    Status status;
    uint16_t current, maximum;
    ReplyIssue issue;
    size_t bufferLength;
    uint8_t bodyLength, echoed, rejectedFeatureType;
} Value;
const char *issueName(ReplyIssue);
typedef struct { Status status; bool hasVCP, listed, typeB, typeC, automatic, listed6B, listed6F; } Features;
typedef struct { Value input, upstream; Features caps; } Result;
typedef Status (*Exchange)(void *, Query, size_t, uint8_t *, size_t *);

bool targetEDID(const uint8_t *, size_t);
bool requestPacket(Query, size_t, Packet *);
bool allowedPacket(const Packet *);
Features capabilities(Exchange, void *);
Result probe(Exchange, void *);
typedef struct {
    Value result;
    uint8_t featureType;
    uint16_t observedMaximum, observedCurrent;
} E4Observation;
E4Observation observeE4(Exchange, void *);
const char *statusName(Status);

typedef struct {
    void *context;
    bool (*sameTarget)(void *);
    bool (*sendQuery)(void *, const Packet *);
    bool (*readReply)(void *, uint8_t *, size_t);
} Reader;
Status boundExchange(void *, Query, size_t, uint8_t *, size_t *);

enum { CROSS_COUNT = 5 };
typedef enum { INCOMPLETE, NO_CONTRAST, STABLE, FOLLOWS_PREVIOUS, VARIED } Pattern;
typedef struct {
    Value samples[CROSS_COUNT];
    Pattern current, maximum;
} CrossResult;
CrossResult crossCheck(Exchange, void *, Query);
const char *patternName(Pattern);
