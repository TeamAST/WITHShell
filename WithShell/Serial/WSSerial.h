#pragma once

#include <stdbool.h>
#include <stdint.h>

/* 시리얼 포트의 termios·ioctl 제어. Swift에서 쓸 수 없는 매크로(_IOW 등)를 감싼다.
 * 모든 함수는 성공하면 0, 실패하면 errno 값을 돌려준다. */

typedef enum {
    WS_SERIAL_FLOW_NONE = 0,
    WS_SERIAL_FLOW_XONXOFF,
    WS_SERIAL_FLOW_RTSCTS,
    WS_SERIAL_FLOW_DTRDSR,
} ws_serial_flow;

typedef enum {
    WS_SERIAL_PARITY_NONE = 0,
    WS_SERIAL_PARITY_ODD,
    WS_SERIAL_PARITY_EVEN,
} ws_serial_parity;

typedef struct {
    uint32_t baud_rate;
    uint8_t data_bits; /* 5–8 */
    ws_serial_parity parity;
    bool two_stop_bits; /* 5비트일 때는 하드웨어가 1.5비트로 처리 */
    ws_serial_flow flow;
    bool discard_parity_errors;
    bool hangup_on_close; /* 닫을 때 DTR을 내린다 */
    bool low_latency;
} ws_serial_config;

/* 모뎀 신호 비트 */
enum {
    WS_SERIAL_DTR = 1 << 0,
    WS_SERIAL_RTS = 1 << 1,
    WS_SERIAL_CTS = 1 << 2,
    WS_SERIAL_DSR = 1 << 3,
    WS_SERIAL_DCD = 1 << 4,
    WS_SERIAL_RI = 1 << 5,
};

int ws_serial_open(const char *path, bool exclusive, int *fd_out);
int ws_serial_configure(int fd, const ws_serial_config *config);
int ws_serial_get_signals(int fd, uint32_t *signals_out);
/* signal: WS_SERIAL_DTR 또는 WS_SERIAL_RTS */
int ws_serial_set_signal(int fd, uint32_t signal, bool on);
int ws_serial_set_break(int fd, bool on);
/* 남은 출력을 버리고 닫는다 (흐름 제어로 막힌 출력 때문에 close가 멈추지 않게) */
void ws_serial_close(int fd);
