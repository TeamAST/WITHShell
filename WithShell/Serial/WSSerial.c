#include "WSSerial.h"

#include <errno.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

#include <IOKit/serial/ioss.h>

int ws_serial_open(const char *path, bool exclusive, int *fd_out) {
    /* O_NONBLOCK: 캐리어(DCD)를 기다리며 멈추지 않게 한다 */
    const int fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno;
    if (!isatty(fd)) {
        close(fd);
        return ENOTTY;
    }
    if (exclusive && ioctl(fd, TIOCEXCL) != 0) {
        const int error = errno;
        close(fd);
        return error;
    }
    *fd_out = fd;
    return 0;
}

static bool is_standard_speed(uint32_t rate) {
    static const uint32_t rates[] = { 50, 75, 110, 134, 150, 200, 300, 600, 1200, 1800, 2400, 4800,
                                      7200, 9600, 14400, 19200, 28800, 38400, 57600, 76800, 115200, 230400 };
    for (unsigned i = 0; i < sizeof(rates) / sizeof(rates[0]); i++) {
        if (rates[i] == rate) return true;
    }
    return false;
}

int ws_serial_configure(int fd, const ws_serial_config *config) {
    struct termios t;
    if (tcgetattr(fd, &t) != 0) return errno;

    cfmakeraw(&t);
    t.c_cc[VMIN] = 1; /* read()가 0이면 장치가 사라진 것 */
    t.c_cc[VTIME] = 0;

    t.c_iflag &= ~(tcflag_t)(IXON | IXOFF | IXANY | INPCK | IGNPAR | PARMRK | ISTRIP);
    t.c_iflag |= IGNBRK;
    t.c_cflag &= ~(tcflag_t)(CSIZE | PARENB | PARODD | CSTOPB | CRTSCTS | CDTR_IFLOW | CDSR_OFLOW | CCAR_OFLOW | HUPCL);
    t.c_cflag |= CREAD | CLOCAL;

    tcflag_t framing = 0;
    switch (config->data_bits) {
        case 5: framing |= CS5; break;
        case 6: framing |= CS6; break;
        case 7: framing |= CS7; break;
        case 8: framing |= CS8; break;
        default: return EINVAL;
    }
    if (config->parity != WS_SERIAL_PARITY_NONE) {
        framing |= PARENB;
        if (config->parity == WS_SERIAL_PARITY_ODD) framing |= PARODD;
        if (config->discard_parity_errors) t.c_iflag |= INPCK | IGNPAR;
    }
    if (config->two_stop_bits) framing |= CSTOPB;
    t.c_cflag |= framing;

    switch (config->flow) {
        case WS_SERIAL_FLOW_NONE: break;
        case WS_SERIAL_FLOW_XONXOFF:
            t.c_iflag |= IXON | IXOFF;
            t.c_cc[VSTART] = 0x11;
            t.c_cc[VSTOP] = 0x13;
            break;
        case WS_SERIAL_FLOW_RTSCTS: t.c_cflag |= CRTSCTS; break;
        case WS_SERIAL_FLOW_DTRDSR: t.c_cflag |= CDTR_IFLOW | CDSR_OFLOW; break;
    }
    if (config->hangup_on_close) t.c_cflag |= HUPCL;

    /* 표준이 아닌 속도는 tcsetattr이 거부하므로 IOSSIOSPEED로 따로 설정한다 */
    const bool standard = is_standard_speed(config->baud_rate);
    if (cfsetspeed(&t, standard ? config->baud_rate : B9600) != 0) return errno;
    if (tcsetattr(fd, TCSANOW, &t) != 0) return errno;

    /* tcsetattr은 일부만 적용돼도 성공을 돌려주므로 실제 값을 확인한다 */
    struct termios actual;
    if (tcgetattr(fd, &actual) != 0) return errno;
    const tcflag_t mask = CSIZE | PARENB | PARODD | CSTOPB;
    if ((actual.c_cflag & mask) != framing) return ENOTSUP;

    if (!standard) {
        speed_t speed = config->baud_rate;
        if (ioctl(fd, IOSSIOSPEED, &speed) != 0) return ERANGE;
    }

    /* 지연 설정은 지원하지 않는 드라이버가 있어 실패해도 넘어간다.
     * 0은 드라이버 기본값으로 되돌린다. */
    unsigned long latency = config->low_latency ? 1 : 0;
    (void)ioctl(fd, IOSSDATALAT, &latency);
    return 0;
}

int ws_serial_get_signals(int fd, uint32_t *signals_out) {
    int bits = 0;
    if (ioctl(fd, TIOCMGET, &bits) != 0) return errno;
    uint32_t signals = 0;
    if (bits & TIOCM_DTR) signals |= WS_SERIAL_DTR;
    if (bits & TIOCM_RTS) signals |= WS_SERIAL_RTS;
    if (bits & TIOCM_CTS) signals |= WS_SERIAL_CTS;
    if (bits & TIOCM_DSR) signals |= WS_SERIAL_DSR;
    if (bits & TIOCM_CD) signals |= WS_SERIAL_DCD;
    if (bits & TIOCM_RI) signals |= WS_SERIAL_RI;
    *signals_out = signals;
    return 0;
}

int ws_serial_set_signal(int fd, uint32_t signal, bool on) {
    int bits = 0;
    if (signal & WS_SERIAL_DTR) bits |= TIOCM_DTR;
    if (signal & WS_SERIAL_RTS) bits |= TIOCM_RTS;
    return ioctl(fd, on ? TIOCMBIS : TIOCMBIC, &bits) == 0 ? 0 : errno;
}

int ws_serial_set_break(int fd, bool on) {
    return ioctl(fd, on ? TIOCSBRK : TIOCCBRK) == 0 ? 0 : errno;
}

void ws_serial_close(int fd) {
    (void)tcflush(fd, TCIOFLUSH);
    (void)close(fd);
}
