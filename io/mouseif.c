#include <compiler.h>
#include <cpucore.h>
#include <io/iocore.h>
#include <keystat.h>
#include <mousemng.h>
#include <pccore.h>

// マウス ver0.28
// 一部のゲームでマウスデータを切り捨てるので正常な動かなくなる事がある
// それを救う為に 均等に移動データが伝わるようにしなければならない

static int mouseif_limitcounter = 0;
#if !defined(VAEG_EXT)
static UINT32 mouseif_rapidlastc = 0;
#endif
//static int mouseif_test = 0;

/// 축 이동량을 지정한 최소·최대 범위로 제한한다.
///
/// - Parameters:
///   - value: 원본 이동량(32비트 연산 결과로 16비트 래핑 방지).
///   - minValue: 최소 허용값.
///   - maxValue: 최대 허용값.
/// - Returns: 범위 내로 클램핑된 이동량.
static SINT16 clampMouseAxis(SINT32 value, SINT16 minValue, SINT16 maxValue) {

  if (value < minValue) {
    return minValue;
  }
  if (value > maxValue) {
    return maxValue;
  }
  return (SINT16)value;
}

// 絶対座標モードと相対座標移動量の食い違い問題を抑制するために、このフラグが0より大きいときはマウス移動量を0にする
int mouseif_absflag = 0;

void mouseif_sync(void) {

  // 前回の分を補正 (상한 ±512 로 무한 누적 방지)
  mouseif.x = clampMouseAxis((SINT32)mouseif.x + (SINT32)mouseif.rx, -512, 512);
  mouseif.y = clampMouseAxis((SINT32)mouseif.y + (SINT32)mouseif.ry, -512, 512);

  // 今回の移動量を取得
  mouseif.b = mousemng_getstat(&mouseif.sx, &mouseif.sy, 1);
  if (np2cfg.KEY_MODE == 3) {
    mouseif.b &= keystat_getmouse(&mouseif.sx, &mouseif.sy);
  }
  if (mouseif_absflag > 0) {
    // マウスカーソルブレ回避のために移動量を0にする (직전 이월 잔여분도 함께 비워 드리프트 방지)
    mouseif.x = 0;
    mouseif.y = 0;
    if ((mouseif.sx || mouseif.sy)) {
      // 全く動かないと反応しないことがあるので、1pxぶれさせる
      int absx = mouseif.sx >= 0 ? mouseif.sx : -mouseif.sx;
      int absy = mouseif.sy >= 0 ? mouseif.sy : -mouseif.sy;
      int delta = MAX(absx, absy);
      if (delta > 0) {
        mouseif.sx /= delta;
        mouseif.sy /= delta;
      }
    } else {
      mouseif.sx = 0;
      mouseif.sy = 0;
    }
  }
  mouseif.rx = mouseif.sx;
  mouseif.ry = mouseif.sy;

#if defined(VAEG_FIX)
  mouseif.lastc = CPU_CLOCK + CPU_BASECLOCK - CPU_REMCLOCK;
#else
  mouseif.lastc = CPU_CLOCK + CPU_BASECLOCK + CPU_REMCLOCK;
#endif
#if !defined(VAEG_EXT)
  mouseif_rapidlastc = mouseif.lastc;
#endif

  // XXX: 何故かマウスイベントが消えることがあるので復活させる･･･ np21w ver.0.86
  // rev.79
  if (!(mouseif.upd8255.portc & 0x10)) {
    if (!nevent_iswork(NEVENT_MOUSE)) {
      nevent_set(NEVENT_MOUSE, mouseif.intrclock << mouseif.timing, mouseint,
                 NEVENT_ABSOLUTE);
    }
  }
}

static void calc_mousexy(void) {

#if defined(VAEG_EXT)
  static UINT32 rapidlastc;
#endif

  UINT32 clk;
  SINT32 diff;

#if defined(VAEG_FIX)
  clk = CPU_CLOCK + CPU_BASECLOCK - CPU_REMCLOCK;
#else
  clk = CPU_CLOCK + CPU_BASECLOCK + CPU_REMCLOCK;
#endif
  diff = (SINT32)(clk - mouseif.lastc);
  if ((diff >= 2000) && (mouseif.moveclock > 0)) {
    SINT32 elapsed;
    SINT32 deliveredX;
    SINT32 targetX;
    SINT32 dx;
    SINT32 deliveredY;
    SINT32 targetY;
    SINT32 dy;

#if !defined(VAEG_EXT)
    if ((SINT32)(clk - mouseif_rapidlastc) >= 2000) {
      mouseif.rapid ^= 0xa0;
      mouseif_rapidlastc = clk;
    }
#endif
    elapsed = diff / 1000;
    if (elapsed > (SINT32)mouseif.moveclock) {
      elapsed = (SINT32)mouseif.moveclock;
    }
    /* 프레임 시작 클럭 기준으로 누적 목표치를 계산해 소량 이동 정수 절삭 누락을 방지한다 */
    deliveredX = (SINT32)mouseif.sx - (SINT32)mouseif.rx;
    targetX = (SINT32)(((SINT64)mouseif.sx * (SINT64)elapsed) / (SINT64)mouseif.moveclock);
    dx = targetX - deliveredX;
    if (mouseif.sx > 0) {
      if (dx < 0) {
        dx = 0;
      }
      if (dx > mouseif.rx) {
        dx = mouseif.rx;
      }
    } else if (mouseif.sx < 0) {
      if (dx > 0) {
        dx = 0;
      }
      if (dx < mouseif.rx) {
        dx = mouseif.rx;
      }
    } else {
      dx = 0;
    }
    mouseif.x = clampMouseAxis((SINT32)mouseif.x + dx, -512, 512);
    mouseif.rx -= (SINT16)dx;

    deliveredY = (SINT32)mouseif.sy - (SINT32)mouseif.ry;
    targetY = (SINT32)(((SINT64)mouseif.sy * (SINT64)elapsed) / (SINT64)mouseif.moveclock);
    dy = targetY - deliveredY;
    if (mouseif.sy > 0) {
      if (dy < 0) {
        dy = 0;
      }
      if (dy > mouseif.ry) {
        dy = mouseif.ry;
      }
    } else if (mouseif.sy < 0) {
      if (dy > 0) {
        dy = 0;
      }
      if (dy < mouseif.ry) {
        dy = mouseif.ry;
      }
    } else {
      dy = 0;
    }
    mouseif.y = clampMouseAxis((SINT32)mouseif.y + dy, -512, 512);
    mouseif.ry -= (SINT16)dy;
  }

#if defined(VAEG_EXT)
  diff = clock - rapidlastc;
  if (diff > 200000 || diff < 0) {
    mouseif.rapid ^= 0xa0;
    rapidlastc = clock;
  }
#endif
}

void mouseint(NEVENTITEM item) {

  if (item->flag & NEVENT_SETEVENT) {
    if (!(mouseif.upd8255.portc & 0x10)) {
      pic_setirq(0x0d);
      nevent_set(NEVENT_MOUSE, mouseif.intrclock << mouseif.timing, mouseint,
                 NEVENT_RELATIVE);
    }
  }
}

static void setportc(REG8 value) {

  if ((value & 0x80) && (!(mouseif.upd8255.portc & 0x80))) {
    calc_mousexy();
    if (np2cfg.slowmous) {
      /* 저속 제한 모드는 커서 폭주 방지를 위해 -16..15 초과분을 이월하지 않고 폐기한다 */
      mouseif.latch_x = clampMouseAxis((SINT32)mouseif.x, -16, 15);
      mouseif.x = 0;
      mouseif.latch_y = clampMouseAxis((SINT32)mouseif.y, -16, 15);
      mouseif.y = 0;
    } else {
      /* 일반 모드는 래치 범위 초과분을 잔여 이동량으로 이월해 고속 이동 궤적 왜곡을 방지한다 */
      mouseif.latch_x = clampMouseAxis((SINT32)mouseif.x, -128, 127);
      mouseif.latch_y = clampMouseAxis((SINT32)mouseif.y, -128, 127);
      if (mouseif_absflag > 0) {
        mouseif.x = 0;
        mouseif.y = 0;
      } else {
        mouseif.x = clampMouseAxis((SINT32)mouseif.x - (SINT32)mouseif.latch_x, -512, 512);
        mouseif.y = clampMouseAxis((SINT32)mouseif.y - (SINT32)mouseif.latch_y, -512, 512);
      }
    }
    mouseif_limitcounter =
        4; // XXX:
           // カウンタがオーバーフローしてマウスカーソルが暴走するのを回避。ただし、オーバーフロー前提の物があるのでオーバーフローしっぱなしならそのままの値を渡す。
  }
  if ((value ^ mouseif.upd8255.portc) & 0x10) {
    if (!(value & 0x10)) {
      if (!nevent_iswork(NEVENT_MOUSE)) {
        // 割り込みを入れとく → 割り込みはやめとく ver0.86 rev51
        // pic_setirq(0x0d);
        nevent_set(NEVENT_MOUSE, mouseif.intrclock << mouseif.timing, mouseint,
                   NEVENT_ABSOLUTE);
      }
    }
  }
  mouseif.upd8255.portc = (UINT8)value;
}

// ---- I/O

static void IOOUTCALL mouseif_o7fd9(UINT port, REG8 dat) {

  mouseif.upd8255.porta = dat;
  (void)port;
}

static void IOOUTCALL mouseif_o7fdb(UINT port, REG8 dat) {

  mouseif.upd8255.portb = dat;
  (void)port;
}

static void IOOUTCALL mouseif_o7fdd(UINT port, REG8 dat) {

  setportc(dat);
  (void)port;
}

static void IOOUTCALL mouseif_o7fdf(UINT port, REG8 dat) {

  REG8 portc;
  UINT sft;

  portc = 0;
  if (dat & uPD8255_CTRL) {
    mouseif.upd8255.mode = (UINT8)dat;
#if 0
		pic_resetirq(0x0d);
		nevent_set(NEVENT_MOUSE, mouseif.intrclock << mouseif.timing,
												mouseint, NEVENT_ABSOLUTE);
#endif
  } else {
    sft = (dat >> 1) & 7;
    portc = mouseif.upd8255.portc;
    portc &= (~(1 << sft));
    portc |= (dat & 1) << sft;
  }
  setportc(portc);
  (void)port;
}

static REG8 IOINPCALL mouseif_i7fd9(UINT port) {

  SINT16 x;
  SINT16 y;
  REG8 ret;
  REG8 portc;

  if (mouseif.upd8255.mode & uPD8255_PORTA) {
    calc_mousexy();
    ret = mouseif.b;
    if (np2cfg.MOUSERAPID) {
      ret |= mouseif.rapid;
    }
    ret &= 0xf0;
#if 1
    ret |= 0x40; // for shizuku
#else
    ret |= 0x50;
#endif
    portc = mouseif.upd8255.portc;
    if (portc & 0x80) {
      x = mouseif.latch_x;
      y = mouseif.latch_y;
    } else {
      x = mouseif.x;
      y = mouseif.y;
    }
    if (mouseif_absflag > 0) {
      mouseif_absflag--;
    }
    if (portc & 0x40) {
      x = y;
    }
    if (mouseif_limitcounter > 0) {
      if (np2cfg.slowmous) {
        if (x < -16)
          x = -16;
        if (x > +15)
          x = +15;
      } else {
        if (x < -128)
          x = -128;
        if (x > +127)
          x = +127;
      }
      mouseif_limitcounter--;
    }
    if (!(portc & 0x20)) {
      ret |= x & 0x0f;
    } else {
      ret |= (x >> 4) & 0x0f;
    }
    return (ret);
  } else {
    return (mouseif.upd8255.porta);
  }
  (void)port;
}

static REG8 IOINPCALL mouseif_i7fdb(UINT port) {

  if (mouseif.upd8255.mode & uPD8255_PORTB) {
    return (0x40);
  } else {
    return (mouseif.upd8255.portb);
  }
  (void)port;
}

static REG8 IOINPCALL mouseif_i7fdd(UINT port) {

  REG8 mode;
  REG8 ret;

  mode = mouseif.upd8255.mode;
  ret = mouseif.upd8255.portc;
  if (mode & uPD8255_PORTCH) {
    ret &= 0x1f;
  }
  if (mode & uPD8255_PORTCL) {
    ret &= 0xf0;
    ret |= 0x08;
    ret |= (pccore.dipsw[2] >> 5) & 0x04;
    ret |= ((~pccore.dipsw[0]) >> 4) & 0x03;
  }
  (void)port;
  return (ret);
}

static void IOOUTCALL mouseif_obfdb(UINT port, REG8 dat) {

  mouseif.timing = dat & 3;
  (void)port;
}

// ---- I/F

void mouseif_reset(const NP2CFG *pConfig) {

  ZeroMemory(&mouseif, sizeof(mouseif));
#if !defined(VAEG_EXT)
  mouseif_rapidlastc = 0;
#endif
  mouseif.upd8255.porta = 0x00;
  mouseif.upd8255.portb = 0x00;
  mouseif.upd8255.portc = 0xf0; // ver0.82
  mouseif.upd8255.mode = 0x93;
  mouseif_changeclock();
  mouseif.latch_x = -1;
  mouseif.latch_y = -1;

  // mouseif.timing = 2;
  (void)pConfig;
}

void mouseif_bind(void) {

#if !defined(VAEG_EXT)
  mouseif_rapidlastc = mouseif.lastc;
#endif
  iocore_attachout(0x7fd9, mouseif_o7fd9);
  iocore_attachout(0x7fdb, mouseif_o7fdb);
  iocore_attachout(0x7fdd, mouseif_o7fdd);
  iocore_attachout(0x7fdf, mouseif_o7fdf);
  iocore_attachinp(0x7fd9, mouseif_i7fd9);
  iocore_attachinp(0x7fdb, mouseif_i7fdb);
  iocore_attachinp(0x7fdd, mouseif_i7fdd);
  iocore_attachout(0xbfdb, mouseif_obfdb);
}

void mouseif_changeclock(void) {

  mouseif.intrclock = pccore.realclock / 120;
  mouseif.moveclock = pccore.realclock / 56400;
}
