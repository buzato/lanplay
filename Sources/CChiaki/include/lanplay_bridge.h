// Thin C layer between Swift and libchiaki.
// Kept free of chiaki headers so Swift only sees plain C types.
#ifndef LANPLAY_BRIDGE_H
#define LANPLAY_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Library

void lp_init(void);

// MARK: - Streaming session

typedef enum {
	LP_EVENT_CONNECTED = 0,
	LP_EVENT_QUIT = 1,        // a = quit reason, b = 1 when it is an error, text = description
	LP_EVENT_RUMBLE = 2,      // a = left (low freq), b = right (high freq), 0...255
	LP_EVENT_LOGIN_PIN = 3,   // a = 1 when the previous PIN was wrong
	LP_EVENT_LED_COLOR = 4,   // a = 0xRRGGBB, the light bar colour the game asks for
	LP_EVENT_KEYBOARD_OPEN = 5,        // the console opened its on-screen keyboard
	LP_EVENT_KEYBOARD_TEXT = 6,        // text = what the keyboard holds now (typed on the console)
	LP_EVENT_KEYBOARD_CLOSED = 7,      // the console closed it
} LPEventType;

typedef struct {
	void (*on_video)(void *ctx, const uint8_t *buf, size_t size, int32_t frames_lost, bool recovered);
	void (*on_audio_format)(void *ctx, uint32_t channels, uint32_t rate);
	void (*on_audio)(void *ctx, const int16_t *pcm, size_t frames);
	void (*on_event)(void *ctx, int type, int a, int b, const char *text);
	void (*on_log)(void *ctx, int level, const char *msg);
	/// Raw DualSense adaptive trigger effects: mode byte + 10 parameter bytes per trigger.
	void (*on_trigger_effects)(void *ctx, uint8_t mode_left, const uint8_t *left, uint8_t mode_right, const uint8_t *right);
	/// DualSense fine haptics, sent by the PS5 as audio: interleaved stereo S16 at 3000 Hz.
	void (*on_haptics)(void *ctx, const int16_t *pcm, size_t frames);
} LPCallbacks;

typedef enum {
	LP_CODEC_H264 = 0,
	LP_CODEC_H265 = 1,
	LP_CODEC_H265_HDR = 2,   // PS5 only: 10-bit HEVC with HDR10 signalling
} LPCodec;

/// Lets another thread interrupt lp_session_start while it opens the path through PSN (tens of seconds).
/// Free it only after lp_session_start returned.
typedef struct LPCancel LPCancel;
LPCancel *lp_cancel_new(void);
void lp_cancel(LPCancel *c);
void lp_cancel_free(LPCancel *c);

typedef struct {
	const char *host;
	bool ps5;
	char regist_key[16];      // from registration, padded with \0
	uint8_t morning[16];      // rp_key from registration
	uint8_t psn_account_id[8];
	int resolution;           // 1 = 360p, 2 = 540p, 3 = 720p, 4 = 1080p (the PS5 offers nothing larger)
	int fps;                  // 30 or 60
	int bitrate_kbps;         // 0 = preset default
	int codec;                // LPCodec
	double packet_loss_max;   // cap for the loss reported back to the console
	// Internet play through PSN: when psn_token is set, the console is reached by its device id
	// (holepunching through both NATs) and `host`, `regist_key` and `morning` are not used.
	const char *psn_token;
	uint8_t psn_duid[32];
	// 0 = everything; 1 = no audio; 2 = no video (controller or voice only); 3 = neither.
	int disable_av;
	LPCancel *cancel;         // optional
} LPConnectConfig;

typedef struct LPSession LPSession;

/// Starts a session. Returns NULL and fills `err` on failure.
/// Blocks for a few seconds when going through PSN: call it off the main thread.
LPSession *lp_session_start(const LPConnectConfig *cfg, LPCallbacks cb, void *ctx, char *err, size_t err_len);
/// Stops, joins and frees the session. Must not be called from a session callback.
void lp_session_free(LPSession *s);
void lp_session_request_idr(LPSession *s);
/// Asks the console to go into rest mode (the session ends when it does).
void lp_session_goto_bed(LPSession *s);
/// Turns the microphone on or off for the console (connects it the first time).
void lp_session_set_microphone(LPSession *s, bool on);
/// Microphone audio: interleaved stereo S16 at 48 kHz, any number of frames (sent in 10 ms blocks).
void lp_session_push_microphone(LPSession *s, const int16_t *pcm, size_t frames);
void lp_session_set_pin(LPSession *s, const char *pin);
/// The console's on-screen keyboard: replace its text, then confirm or cancel.
void lp_session_keyboard_set_text(LPSession *s, const char *utf8);
void lp_session_keyboard_accept(LPSession *s);
void lp_session_keyboard_reject(LPSession *s);

typedef struct {
	uint32_t buttons;         // ChiakiControllerButton bitmask
	uint8_t l2, r2;
	int16_t lx, ly, rx, ry;
	bool touch_down;
	uint16_t touch_x, touch_y; // 0...1919, 0...941
	bool has_motion;
	float gyro_x, gyro_y, gyro_z;    // rad/s
	float accel_x, accel_y, accel_z; // g, +1 on the axis pointing up at rest
} LPControllerState;

/// iOS / tvOS: root certificates (PEM) for PSN connections; the Mac uses its own trust store.
void lp_set_ca_bundle(const char *path);

void lp_session_set_controller(LPSession *s, const LPControllerState *state);

typedef struct {
	uint64_t packets_received; // current congestion window
	uint64_t packets_lost;
	double bitrate_mbps;
	double rtt_ms;
	uint32_t width, height, fps, bitrate_kbps; // negotiated profile
} LPStats;

void lp_session_stats(LPSession *s, LPStats *out);

// MARK: - Registration

typedef struct {
	char nickname[33];
	char regist_key[16];
	uint8_t rp_key[16];
	uint8_t mac[6];
	int target;
} LPRegisteredHost;

/// result: 0 = success, 1 = failed, 2 = canceled. `host` is only valid during the call.
typedef void (*LPRegistCb)(void *ctx, int result, const LPRegisteredHost *host);
typedef void (*LPLogCb)(void *ctx, int level, const char *msg);

typedef struct LPRegist LPRegist;

LPRegist *lp_regist_start(const char *host, bool ps5, const uint8_t account_id[8], uint32_t pin,
                          LPRegistCb cb, LPLogCb log_cb, void *ctx);
/// Stops and frees. Must not be called from the registration callback.
void lp_regist_free(LPRegist *r);

// MARK: - Discovery

typedef enum {
	LP_HOST_UNKNOWN = 0,
	LP_HOST_READY = 1,    // on, accepting Remote Play
	LP_HOST_STANDBY = 2,  // rest mode, can be woken up
} LPHostState;

typedef struct {
	int state;            // LPHostState
	bool ps5;
	char host_addr[64];
	char host_name[64];
	char host_id[32];     // the console's MAC address as hex
	char running_app[128];
	char running_titleid[32]; // e.g. "PPSA01284" while a game runs
	char system_version[16];  // e.g. "14230000" = 14.23
} LPDiscoveredHost;

/// Called from the discovery thread with every console currently answering.
typedef void (*LPDiscoveryCb)(void *ctx, const LPDiscoveredHost *hosts, size_t count);

typedef struct LPDiscovery LPDiscovery;

/// Broadcasts a search every 500 ms on every IPv4 network the Mac is on.
LPDiscovery *lp_discovery_start(LPDiscoveryCb cb, void *ctx);
/// Also asks each address in `known` (IPv4 text; copied), e.g. the paired consoles.
LPDiscovery *lp_discovery_start_known(LPDiscoveryCb cb, void *ctx, const char *const *known, size_t known_count);
void lp_discovery_free(LPDiscovery *d);

// MARK: - PSN (internet play)

typedef struct {
	bool ps5;
	char name[33];
	uint8_t duid[32];
	bool remote_play_enabled;
} LPPsnDevice;

/// Consoles registered to the PSN account. Returns how many were written, or -1 on error.
/// Blocking network call.
int lp_psn_list_devices(const char *token, bool ps5, LPPsnDevice *out, int max);

// MARK: - Helpers

/// Sends the wake-up packet. Returns 0 on success.
int lp_wakeup(const char *host, const char regist_key[16], bool ps5);
/// System-wide count of UDP datagrams the kernel dropped because a socket buffer was full.
uint64_t lp_udp_fullsock_drops(void);
/// Asks the router (UPnP) to forward the Remote Play ports to the console, so it can be reached
/// from outside through the home's public address. Fills `external_ip` with that address.
/// Returns how many of the ports were opened (0 on failure, with `err` saying why).
int lp_upnp_forward(const char *console_ip, bool ps5, char *external_ip, size_t external_ip_size,
                    char *err, size_t err_size);

/// True when the awdl0 interface (AirDrop/Handoff) is up.
bool lp_awdl_up(void);

#ifdef __cplusplus
}
#endif

#endif
