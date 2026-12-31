#include "lanplay_bridge.h"

#include <chiaki/common.h>
#include <chiaki/session.h>
#include <chiaki/opusdecoder.h>
#include <chiaki/opusencoder.h>
#include <chiaki/regist.h>
#include <chiaki/discovery.h>
#include <chiaki/discoveryservice.h>
#include <chiaki/remote/holepunch.h>
#ifndef _WIN32
#include <arpa/inet.h>
#endif
#ifndef LP_NO_REMOTE // a build without PSN play (no curl, json-c, miniupnpc)
#include <miniupnpc/miniupnpc.h>
#include <miniupnpc/upnpcommands.h>
#endif
#include <chiaki/orientation.h>
#include <chiaki/time.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#ifdef _WIN32 // LANPlay for Windows (mingw-w64): Winsock instead of the BSD headers
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#ifndef LP_NO_UDPSTAT
#define LP_NO_UDPSTAT // no kernel UDP counters to read
#endif
#else
#include <ifaddrs.h>
#include <net/if.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <netinet/udp.h>
#endif
#ifndef LP_NO_UDPSTAT // iOS / tvOS: the kernel's UDP counters are not available
#include <netinet/ip_var.h>
#include <netinet/udp_var.h>
#endif
#ifdef LP_CURL_CA
#include <curl/curl.h>
#endif

// MARK: - Library

static pthread_once_t lib_once = PTHREAD_ONCE_INIT;
static void lib_init_once(void) { chiaki_lib_init(); }
void lp_init(void) { pthread_once(&lib_once, lib_init_once); }

// MARK: - Giving up while connecting

struct LPCancel {
	pthread_mutex_t lock;
	bool canceled;
	ChiakiHolepunchSession hp; // while lp_session_start is opening the path through PSN
};

LPCancel *lp_cancel_new(void)
{
	LPCancel *c = calloc(1, sizeof(LPCancel));
	if(c)
		pthread_mutex_init(&c->lock, NULL);
	return c;
}

void lp_cancel(LPCancel *c)
{
	if(!c)
		return;
	pthread_mutex_lock(&c->lock);
	c->canceled = true;
#ifndef LP_NO_REMOTE
	if(c->hp)
		chiaki_holepunch_main_thread_cancel(c->hp, false); // false: the PSN socket stays up to delete the session there
#endif
	pthread_mutex_unlock(&c->lock);
}

void lp_cancel_free(LPCancel *c)
{
	if(!c)
		return;
	pthread_mutex_destroy(&c->lock);
	free(c);
}

#ifndef LP_NO_REMOTE
/// Sets (or clears) the PSN session `lp_cancel` interrupts. Returns whether it was already canceled.
static bool cancel_watch(LPCancel *c, ChiakiHolepunchSession hp)
{
	if(!c)
		return false;
	pthread_mutex_lock(&c->lock);
	c->hp = hp;
	bool canceled = c->canceled;
	pthread_mutex_unlock(&c->lock);
	return canceled;
}

static bool cancel_requested(LPCancel *c)
{
	if(!c)
		return false;
	pthread_mutex_lock(&c->lock);
	bool canceled = c->canceled;
	pthread_mutex_unlock(&c->lock);
	return canceled;
}
#endif

// MARK: - Session

struct LPSession {
	ChiakiSession session;
	ChiakiLog log;
	ChiakiOpusDecoder opus;
	ChiakiOpusEncoder mic;
	bool mic_connected;
	int16_t mic_block[480 * 2]; // 10 ms of stereo at 48 kHz, what the encoder takes per frame
	size_t mic_fill;
	pthread_mutex_t mic_lock;
	ChiakiControllerState controller;
	int8_t touch_id;
	ChiakiOrientationTracker orientation;
	ChiakiAccelNewZero accel_zero;
	pthread_mutex_t motion_lock;
	bool motion_reset; // set by the console, applied on the next motion sample
	LPCallbacks cb;
	void *ctx;
	char host[256];
};

static void session_log_cb(ChiakiLogLevel level, const char *msg, void *user)
{
	LPSession *s = user;
	if(s->cb.on_log)
		s->cb.on_log(s->ctx, (int)level, msg);
}

// Runs on the takion receive thread. The Swift side copies the buffer and returns at
// once, so the socket keeps being drained while frames decode elsewhere.
static bool video_cb(uint8_t *buf, size_t size, int32_t frames_lost, bool recovered, void *user)
{
	LPSession *s = user;
	if(s->cb.on_video)
		s->cb.on_video(s->ctx, buf, size, frames_lost, recovered);
	return true;
}

static void audio_settings_cb(uint32_t channels, uint32_t rate, void *user)
{
	LPSession *s = user;
	if(s->cb.on_audio_format)
		s->cb.on_audio_format(s->ctx, channels, rate);
}

static void audio_frame_cb(int16_t *buf, size_t samples_count, void *user)
{
	LPSession *s = user;
	if(s->cb.on_audio)
		s->cb.on_audio(s->ctx, buf, samples_count);
}

static void haptics_frame_cb(uint8_t *buf, size_t buf_size, void *user)
{
	LPSession *s = user;
	if(s->cb.on_haptics && buf_size >= 4)
		s->cb.on_haptics(s->ctx, (const int16_t *)buf, buf_size / 4);
}

static void event_cb(ChiakiEvent *e, void *user)
{
	LPSession *s = user;
	if(!s->cb.on_event)
		return;
	switch(e->type)
	{
		case CHIAKI_EVENT_CONNECTED:
			s->cb.on_event(s->ctx, LP_EVENT_CONNECTED, 0, 0, NULL);
			break;
		case CHIAKI_EVENT_QUIT:
		{
			const char *text = e->quit.reason_str ? e->quit.reason_str : chiaki_quit_reason_string(e->quit.reason);
			s->cb.on_event(s->ctx, LP_EVENT_QUIT, (int)e->quit.reason, chiaki_quit_reason_is_error(e->quit.reason) ? 1 : 0, text);
			break;
		}
		case CHIAKI_EVENT_RUMBLE:
			s->cb.on_event(s->ctx, LP_EVENT_RUMBLE, e->rumble.left, e->rumble.right, NULL);
			break;
		case CHIAKI_EVENT_TRIGGER_EFFECTS:
			if(s->cb.on_trigger_effects)
				s->cb.on_trigger_effects(s->ctx,
					e->trigger_effects.type_left, e->trigger_effects.left,
					e->trigger_effects.type_right, e->trigger_effects.right);
			break;
		case CHIAKI_EVENT_LED_COLOR:
			s->cb.on_event(s->ctx, LP_EVENT_LED_COLOR,
				(e->led_state[0] << 16) | (e->led_state[1] << 8) | e->led_state[2], 0, NULL);
			break;
		case CHIAKI_EVENT_MOTION_RESET:
			pthread_mutex_lock(&s->motion_lock);
			s->motion_reset = true;
			pthread_mutex_unlock(&s->motion_lock);
			break;
		case CHIAKI_EVENT_KEYBOARD_OPEN:
			s->cb.on_event(s->ctx, LP_EVENT_KEYBOARD_OPEN, 0, 0, NULL);
			break;
		case CHIAKI_EVENT_KEYBOARD_TEXT_CHANGE:
			s->cb.on_event(s->ctx, LP_EVENT_KEYBOARD_TEXT, 0, 0, e->keyboard.text_str ? e->keyboard.text_str : "");
			break;
		case CHIAKI_EVENT_KEYBOARD_REMOTE_CLOSE:
			s->cb.on_event(s->ctx, LP_EVENT_KEYBOARD_CLOSED, 0, 0, NULL);
			break;
		case CHIAKI_EVENT_LOGIN_PIN_REQUEST:
			s->cb.on_event(s->ctx, LP_EVENT_LOGIN_PIN, e->login_pin_request.pin_incorrect ? 1 : 0, 0, NULL);
			break;
		default:
			break;
	}
}

LPSession *lp_session_start(const LPConnectConfig *cfg, LPCallbacks cb, void *ctx, char *err, size_t err_len)
{
	lp_init();
	LPSession *s = calloc(1, sizeof(LPSession));
	if(!s)
	{
		snprintf(err, err_len, "Sem memória");
		return NULL;
	}
	s->cb = cb;
	s->ctx = ctx;
	s->touch_id = -1;
	snprintf(s->host, sizeof(s->host), "%s", cfg->host);
	chiaki_log_init(&s->log, CHIAKI_LOG_ERROR | CHIAKI_LOG_WARNING | CHIAKI_LOG_INFO, session_log_cb, s);
	chiaki_controller_state_set_idle(&s->controller);
	chiaki_orientation_tracker_init(&s->orientation);
	chiaki_accel_new_zero_set_inactive(&s->accel_zero, false);
	pthread_mutex_init(&s->motion_lock, NULL);

	ChiakiConnectInfo ci;
	memset(&ci, 0, sizeof(ci));
	ci.ps5 = cfg->ps5;
	ci.host = s->host;
	memcpy(ci.regist_key, cfg->regist_key, sizeof(ci.regist_key));
	memcpy(ci.morning, cfg->morning, sizeof(ci.morning));
	memcpy(ci.psn_account_id, cfg->psn_account_id, sizeof(ci.psn_account_id));
	chiaki_connect_video_profile_preset(&ci.video_profile, (ChiakiVideoResolutionPreset)cfg->resolution, (ChiakiVideoFPSPreset)cfg->fps);
	if(cfg->bitrate_kbps > 0)
		ci.video_profile.bitrate = (unsigned int)cfg->bitrate_kbps;
	switch(cfg->codec)
	{
		case LP_CODEC_H265_HDR: ci.video_profile.codec = CHIAKI_CODEC_H265_HDR; break;
		case LP_CODEC_H265: ci.video_profile.codec = CHIAKI_CODEC_H265; break;
		default: ci.video_profile.codec = CHIAKI_CODEC_H264; break;
	}
	ci.video_profile_auto_downgrade = true;
	// The console's on-screen keyboard (typing from here) only on the local network. Over PSN the
	// keyboard enable goes with a made-up signature (libchiaki's ctrl.c has a TODO there); chiaki-ng
	// never enables it, and with it on the console stopped answering right after the session id.
	ci.enable_keyboard = !(cfg->psn_token && cfg->psn_token[0]);
	ci.enable_dualsense = true;
	ci.audio_video_disabled = (ChiakiDisableAudioVideo)(cfg->disable_av & 3);
	ci.auto_regist = false;
	ci.holepunch_session = NULL;
	ci.rudp_sock = NULL;
	ci.packet_loss_max = cfg->packet_loss_max > 0 ? cfg->packet_loss_max : 0.05;
	ci.enable_idr_on_fec_failure = true;

#ifdef LP_NO_REMOTE
	if(cfg->psn_token && cfg->psn_token[0])
	{
		snprintf(err, err_len, "A conexão pela internet não está disponível nesta versão");
		free(s);
		return NULL;
	}
#else
	if(cfg->psn_token && cfg->psn_token[0])
	{
		// Reach the console through PSN: signalling over PSN's servers, then a punched UDP path.
		ChiakiHolepunchSession hp = chiaki_holepunch_session_init(cfg->psn_token, &s->log);
		if(!hp)
		{
			snprintf(err, err_len, "Não foi possível iniciar a conexão pela PSN");
			free(s);
			return NULL;
		}
		// Between the steps too: libchiaki notices a cancel only at some points of each one.
		LPCancel *cancel = cfg->cancel;
		ChiakiErrorCode hr = cancel_watch(cancel, hp) ? CHIAKI_ERR_CANCELED : CHIAKI_ERR_SUCCESS;
		if(hr == CHIAKI_ERR_SUCCESS)
			chiaki_holepunch_upnp_discover(hp); // optional: opens a port on the router when UPnP is on
		if(hr == CHIAKI_ERR_SUCCESS)
			hr = cancel_requested(cancel) ? CHIAKI_ERR_CANCELED : chiaki_holepunch_session_create(hp);
		if(hr == CHIAKI_ERR_SUCCESS)
			hr = cancel_requested(cancel) ? CHIAKI_ERR_CANCELED : holepunch_session_create_offer(hp);
		if(hr == CHIAKI_ERR_SUCCESS)
			hr = cancel_requested(cancel) ? CHIAKI_ERR_CANCELED : chiaki_holepunch_session_start(hp, cfg->psn_duid,
				cfg->ps5 ? CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 : CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4);
		if(hr == CHIAKI_ERR_SUCCESS)
			hr = cancel_requested(cancel) ? CHIAKI_ERR_CANCELED : chiaki_holepunch_session_punch_hole(hp, CHIAKI_HOLEPUNCH_PORT_TYPE_CTRL);
		// From here on `hp` is freed below or belongs to the session: lp_cancel must not touch it.
		if(cancel_watch(cancel, NULL) && hr == CHIAKI_ERR_SUCCESS)
			hr = CHIAKI_ERR_CANCELED;
		if(hr != CHIAKI_ERR_SUCCESS)
		{
			snprintf(err, err_len, "Não foi possível alcançar o console pela internet: %s", chiaki_error_string(hr));
			chiaki_holepunch_session_fini(hp);
			free(s);
			return NULL;
		}
		ci.holepunch_session = hp; // the session owns it from here on
		ci.host = "psn";
	}
#endif

	ChiakiErrorCode r = chiaki_session_init(&s->session, &ci, &s->log);
	if(r != CHIAKI_ERR_SUCCESS)
	{
		snprintf(err, err_len, "Falha ao iniciar a sessão: %s", chiaki_error_string(r));
		pthread_mutex_destroy(&s->motion_lock);
		free(s);
		return NULL;
	}

	chiaki_opus_decoder_init(&s->opus, &s->log);
	chiaki_opus_encoder_init(&s->mic, &s->log);
	pthread_mutex_init(&s->mic_lock, NULL);
	ChiakiAudioHeader mic_header;
	chiaki_audio_header_set(&mic_header, 2, 16, 48000, 480);
	chiaki_opus_encoder_header(&mic_header, &s->mic, &s->session);
	chiaki_opus_decoder_set_cb(&s->opus, audio_settings_cb, audio_frame_cb, s);
	ChiakiAudioSink sink;
	chiaki_opus_decoder_get_sink(&s->opus, &sink);
	chiaki_session_set_audio_sink(&s->session, &sink);
	chiaki_session_set_video_sample_cb(&s->session, video_cb, s);
	ChiakiAudioSink haptics;
	memset(&haptics, 0, sizeof(haptics));
	haptics.user = s;
	haptics.frame_cb = haptics_frame_cb;
	chiaki_session_set_haptics_sink(&s->session, &haptics);
	chiaki_session_set_event_cb(&s->session, event_cb, s);

	r = chiaki_session_start(&s->session);
	if(r != CHIAKI_ERR_SUCCESS)
	{
		snprintf(err, err_len, "Falha ao conectar: %s", chiaki_error_string(r));
		chiaki_session_fini(&s->session);
		chiaki_opus_decoder_fini(&s->opus);
		chiaki_opus_encoder_fini(&s->mic);
		pthread_mutex_destroy(&s->mic_lock);
		pthread_mutex_destroy(&s->motion_lock);
		free(s);
		return NULL;
	}
	return s;
}

void lp_session_free(LPSession *s)
{
	if(!s)
		return;
	chiaki_session_stop(&s->session);
	chiaki_session_join(&s->session);
	chiaki_session_fini(&s->session);
	chiaki_opus_decoder_fini(&s->opus);
	chiaki_opus_encoder_fini(&s->mic);
	pthread_mutex_destroy(&s->mic_lock);
	pthread_mutex_destroy(&s->motion_lock);
	free(s);
}

void lp_session_set_microphone(LPSession *s, bool on)
{
	if(!s)
		return;
	if(on && !s->mic_connected)
	{
		chiaki_session_connect_microphone(&s->session);
		s->mic_connected = true;
	}
	if(s->mic_connected)
		chiaki_session_toggle_microphone(&s->session, !on);
}

void lp_session_push_microphone(LPSession *s, const int16_t *pcm, size_t frames)
{
	if(!s || !pcm)
		return;
	pthread_mutex_lock(&s->mic_lock);
	for(size_t i = 0; i < frames; i++)
	{
		s->mic_block[s->mic_fill * 2] = pcm[i * 2];
		s->mic_block[s->mic_fill * 2 + 1] = pcm[i * 2 + 1];
		if(++s->mic_fill == 480)
		{
			chiaki_opus_encoder_frame(s->mic_block, &s->mic);
			s->mic_fill = 0;
		}
	}
	pthread_mutex_unlock(&s->mic_lock);
}

void lp_session_request_idr(LPSession *s)
{
	if(s)
		chiaki_session_request_idr(&s->session);
}

void lp_session_goto_bed(LPSession *s)
{
	if(s)
		chiaki_session_goto_bed(&s->session);
}

void lp_session_keyboard_set_text(LPSession *s, const char *utf8)
{
	if(s && utf8)
		chiaki_session_keyboard_set_text(&s->session, utf8);
}

void lp_session_keyboard_accept(LPSession *s)
{
	if(s)
		chiaki_session_keyboard_accept(&s->session);
}

void lp_session_keyboard_reject(LPSession *s)
{
	if(s)
		chiaki_session_keyboard_reject(&s->session);
}

void lp_session_set_pin(LPSession *s, const char *pin)
{
	if(s && pin)
		chiaki_session_set_login_pin(&s->session, (const uint8_t *)pin, strlen(pin));
}

void lp_session_set_controller(LPSession *s, const LPControllerState *in)
{
	if(!s || !in)
		return;
	ChiakiControllerState *c = &s->controller;
	c->buttons = in->buttons;
	c->l2_state = in->l2;
	c->r2_state = in->r2;
	c->left_x = in->lx;
	c->left_y = in->ly;
	c->right_x = in->rx;
	c->right_y = in->ry;

	if(in->touch_down)
	{
		if(s->touch_id < 0)
			s->touch_id = chiaki_controller_state_start_touch(c, in->touch_x, in->touch_y);
		else
			chiaki_controller_state_set_touch_pos(c, (uint8_t)s->touch_id, in->touch_x, in->touch_y);
	}
	else if(s->touch_id >= 0)
	{
		chiaki_controller_state_stop_touch(c, (uint8_t)s->touch_id);
		s->touch_id = -1;
	}
	if(in->has_motion)
	{
		// Same Madgwick filter chiaki-ng uses, so games get a stable orientation quaternion.
		pthread_mutex_lock(&s->motion_lock);
		if(s->motion_reset)
		{
			chiaki_orientation_tracker_init(&s->orientation);
			s->motion_reset = false;
		}
		pthread_mutex_unlock(&s->motion_lock);
		chiaki_orientation_tracker_update(&s->orientation,
			in->gyro_x, in->gyro_y, in->gyro_z,
			in->accel_x, in->accel_y, in->accel_z,
			&s->accel_zero, false, (uint32_t)chiaki_time_now_monotonic_us());
		chiaki_orientation_tracker_apply_to_controller_state(&s->orientation, c);
	}
	chiaki_session_set_controller_state(&s->session, c);
}

void lp_session_stats(LPSession *s, LPStats *out)
{
	memset(out, 0, sizeof(*out));
	if(!s)
		return;
	uint64_t received = 0, lost = 0;
	chiaki_packet_stats_get(&s->session.stream_connection.packet_stats, false, &received, &lost);
	out->packets_received = received;
	out->packets_lost = lost;
	out->bitrate_mbps = s->session.stream_connection.measured_bitrate;
	out->rtt_ms = (double)s->session.rtt_us / 1000.0;
	out->width = s->session.connect_info.video_profile.width;
	out->height = s->session.connect_info.video_profile.height;
	out->fps = s->session.connect_info.video_profile.max_fps;
	out->bitrate_kbps = s->session.connect_info.video_profile.bitrate;
}

// MARK: - Registration

struct LPRegist {
	ChiakiRegist regist;
	ChiakiLog log;
	LPRegistCb cb;
	LPLogCb log_cb;
	void *ctx;
	char host[256];
};

static void regist_log_cb(ChiakiLogLevel level, const char *msg, void *user)
{
	LPRegist *r = user;
	if(r->log_cb)
		r->log_cb(r->ctx, (int)level, msg);
}

static void regist_cb(ChiakiRegistEvent *event, void *user)
{
	LPRegist *r = user;
	if(!r->cb)
		return;
	switch(event->type)
	{
		case CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS:
		{
			LPRegisteredHost h;
			memset(&h, 0, sizeof(h));
			ChiakiRegisteredHost *src = event->registered_host;
			snprintf(h.nickname, sizeof(h.nickname), "%s", src->server_nickname);
			memcpy(h.regist_key, src->rp_regist_key, sizeof(h.regist_key));
			memcpy(h.rp_key, src->rp_key, sizeof(h.rp_key));
			memcpy(h.mac, src->server_mac, sizeof(h.mac));
			h.target = (int)src->target;
			r->cb(r->ctx, 0, &h);
			break;
		}
		case CHIAKI_REGIST_EVENT_TYPE_FINISHED_FAILED:
			r->cb(r->ctx, 1, NULL);
			break;
		case CHIAKI_REGIST_EVENT_TYPE_FINISHED_CANCELED:
			r->cb(r->ctx, 2, NULL);
			break;
	}
}

LPRegist *lp_regist_start(const char *host, bool ps5, const uint8_t account_id[8], uint32_t pin,
                          LPRegistCb cb, LPLogCb log_cb, void *ctx)
{
	lp_init();
	LPRegist *r = calloc(1, sizeof(LPRegist));
	if(!r)
		return NULL;
	r->cb = cb;
	r->log_cb = log_cb;
	r->ctx = ctx;
	snprintf(r->host, sizeof(r->host), "%s", host);
	chiaki_log_init(&r->log, CHIAKI_LOG_ERROR | CHIAKI_LOG_WARNING | CHIAKI_LOG_INFO, regist_log_cb, r);

	ChiakiRegistInfo info;
	memset(&info, 0, sizeof(info));
	info.target = ps5 ? CHIAKI_TARGET_PS5_1 : CHIAKI_TARGET_PS4_10;
	info.host = r->host;
	info.broadcast = false;
	info.psn_online_id = NULL;
	memcpy(info.psn_account_id, account_id, CHIAKI_PSN_ACCOUNT_ID_SIZE);
	info.pin = pin;
	info.console_pin = 0;
	info.holepunch_info = NULL;
	info.rudp = NULL;

	if(chiaki_regist_start(&r->regist, &r->log, &info, regist_cb, r) != CHIAKI_ERR_SUCCESS)
	{
		free(r);
		return NULL;
	}
	return r;
}

void lp_regist_free(LPRegist *r)
{
	if(!r)
		return;
	chiaki_regist_stop(&r->regist);
	chiaki_regist_fini(&r->regist);
	free(r);
}

// MARK: - Discovery

struct LPDiscovery {
	ChiakiDiscoveryService service;
	ChiakiLog log;
	LPDiscoveryCb cb;
	void *ctx;
};

static void discovery_cb(ChiakiDiscoveryHost *hosts, size_t count, void *user)
{
	LPDiscovery *d = user;
	if(!d->cb)
		return;
	LPDiscoveredHost out[16];
	size_t n = count < 16 ? count : 16;
	memset(out, 0, sizeof(out));
	for(size_t i = 0; i < n; i++)
	{
		ChiakiDiscoveryHost *h = &hosts[i];
		out[i].state = h->state == CHIAKI_DISCOVERY_HOST_STATE_READY ? LP_HOST_READY
			: h->state == CHIAKI_DISCOVERY_HOST_STATE_STANDBY ? LP_HOST_STANDBY : LP_HOST_UNKNOWN;
		out[i].ps5 = chiaki_discovery_host_is_ps5(h);
		snprintf(out[i].host_addr, sizeof(out[i].host_addr), "%s", h->host_addr ? h->host_addr : "");
		snprintf(out[i].host_name, sizeof(out[i].host_name), "%s", h->host_name ? h->host_name : "");
		snprintf(out[i].host_id, sizeof(out[i].host_id), "%s", h->host_id ? h->host_id : "");
		snprintf(out[i].running_app, sizeof(out[i].running_app), "%s", h->running_app_name ? h->running_app_name : "");
		snprintf(out[i].running_titleid, sizeof(out[i].running_titleid), "%s", h->running_app_titleid ? h->running_app_titleid : "");
		snprintf(out[i].system_version, sizeof(out[i].system_version), "%s", h->system_version ? h->system_version : "");
	}
	d->cb(d->ctx, out, n);
}

#ifdef _WIN32
/// The directed broadcast address of every IPv4 network this PC is on.
static size_t windows_broadcasts(struct sockaddr_storage *out, size_t max)
{
	ULONG size = 16 * 1024;
	IP_ADAPTER_ADDRESSES *list = NULL;
	ULONG r = ERROR_BUFFER_OVERFLOW;
	for(int i = 0; i < 4 && r == ERROR_BUFFER_OVERFLOW; i++) // the list can grow between two calls
	{
		free(list);
		list = malloc(size);
		if(!list)
			return 0;
		r = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER, NULL, list, &size);
	}
	size_t count = 0;
	for(IP_ADAPTER_ADDRESSES *a = r == NO_ERROR ? list : NULL; a && count < max; a = a->Next)
	{
		if(a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK)
			continue;
		for(IP_ADAPTER_UNICAST_ADDRESS *u = a->FirstUnicastAddress; u && count < max; u = u->Next)
		{
			if(!u->Address.lpSockaddr || u->Address.lpSockaddr->sa_family != AF_INET
				|| u->OnLinkPrefixLength == 0 || u->OnLinkPrefixLength > 30)
				continue;
			uint32_t address = ntohl(((struct sockaddr_in *)u->Address.lpSockaddr)->sin_addr.s_addr);
			struct sockaddr_in b;
			memset(&b, 0, sizeof(b));
			b.sin_family = AF_INET;
			b.sin_addr.s_addr = htonl(address | (0xffffffffu >> u->OnLinkPrefixLength));
			memset(&out[count], 0, sizeof(out[count]));
			memcpy(&out[count++], &b, sizeof(b));
		}
	}
	free(list);
	return count;
}
#endif

LPDiscovery *lp_discovery_start(LPDiscoveryCb cb, void *ctx)
{
	return lp_discovery_start_known(cb, ctx, NULL, 0);
}

LPDiscovery *lp_discovery_start_known(LPDiscoveryCb cb, void *ctx, const char *const *known, size_t known_count)
{
	lp_init();
	LPDiscovery *d = calloc(1, sizeof(LPDiscovery));
	if(!d)
		return NULL;
	d->cb = cb;
	d->ctx = ctx;
	chiaki_log_init(&d->log, CHIAKI_LOG_ERROR, chiaki_log_cb_print, NULL);

	ChiakiDiscoveryServiceOptions options;
	memset(&options, 0, sizeof(options));
	options.ping_ms = 500;
	options.ping_initial_ms = 0;
	options.hosts_max = 16;
	options.host_drop_pings = 4;
	options.cb = discovery_cb;
	options.cb_user = d;

	struct sockaddr_in all = {0};
	all.sin_family = AF_INET;
	all.sin_addr.s_addr = 0xffffffff; // 255.255.255.255
	struct sockaddr_storage send_addr;
	memset(&send_addr, 0, sizeof(send_addr));
	memcpy(&send_addr, &all, sizeof(all));
	options.send_addr = &send_addr;
	options.send_addr_size = sizeof(all);

	// Also the directed broadcast of each network (e.g. 192.168.1.255), which routers forward more reliably.
	// Windows sends 255.255.255.255 through one network only, the one with the lowest metric: with a cable to
	// another computer plugged in, the console on the Wi-Fi never heard it.
	struct sockaddr_storage broadcasts[16];
	size_t broadcast_count = 0;
#ifdef _WIN32
	broadcast_count = windows_broadcasts(broadcasts, 12); // the rest for the paired consoles
#else
	struct ifaddrs *list = NULL;
	if(getifaddrs(&list) == 0)
	{
		for(struct ifaddrs *i = list; i && broadcast_count < 16; i = i->ifa_next)
		{
			if(!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !(i->ifa_flags & IFF_BROADCAST)
				|| !(i->ifa_flags & IFF_UP) || (i->ifa_flags & IFF_LOOPBACK) || !i->ifa_broadaddr)
				continue;
			struct sockaddr_in b = {0};
			b.sin_family = AF_INET;
			b.sin_addr = ((struct sockaddr_in *)i->ifa_broadaddr)->sin_addr;
			memset(&broadcasts[broadcast_count], 0, sizeof(struct sockaddr_storage));
			memcpy(&broadcasts[broadcast_count++], &b, sizeof(b));
		}
		freeifaddrs(list);
	}
#endif
	// And the consoles already paired, each at its last address: a console in rest mode on Wi-Fi misses
	// many broadcasts, and answers a packet of its own far more often.
	for(size_t i = 0; known && i < known_count && broadcast_count < 16; i++)
	{
		struct sockaddr_in k = {0};
		k.sin_family = AF_INET;
		if(!known[i] || inet_pton(AF_INET, known[i], &k.sin_addr) != 1)
			continue; // a host name
		memset(&broadcasts[broadcast_count], 0, sizeof(struct sockaddr_storage));
		memcpy(&broadcasts[broadcast_count++], &k, sizeof(k));
	}
	options.broadcast_addrs = broadcast_count ? broadcasts : NULL;
	options.broadcast_num = broadcast_count;

	if(chiaki_discovery_service_init(&d->service, &options, &d->log) != CHIAKI_ERR_SUCCESS)
	{
		free(d);
		return NULL;
	}
	return d;
}

void lp_discovery_free(LPDiscovery *d)
{
	if(!d)
		return;
	chiaki_discovery_service_fini(&d->service);
	free(d);
}

// MARK: - PSN

int lp_psn_list_devices(const char *token, bool ps5, LPPsnDevice *out, int max)
{
#ifdef LP_NO_REMOTE
	(void)token; (void)ps5; (void)out; (void)max;
	return -1;
#else
	lp_init();
	ChiakiLog log;
	chiaki_log_init(&log, CHIAKI_LOG_ERROR, chiaki_log_cb_print, NULL);
	ChiakiHolepunchDeviceInfo *devices = NULL;
	size_t count = 0;
	if(chiaki_holepunch_list_devices(token, ps5 ? CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 : CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS4,
			&devices, &count, &log) != CHIAKI_ERR_SUCCESS)
		return -1;
	int n = 0;
	for(size_t i = 0; i < count && n < max; i++, n++)
	{
		memset(&out[n], 0, sizeof(out[n]));
		out[n].ps5 = devices[i].type == CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5;
		snprintf(out[n].name, sizeof(out[n].name), "%s", devices[i].device_name);
		memcpy(out[n].duid, devices[i].device_uid, sizeof(out[n].duid));
		out[n].remote_play_enabled = devices[i].remoteplay_enabled;
	}
	chiaki_holepunch_free_device_list(&devices);
	return n;
#endif
}

// MARK: - CA bundle (iOS / tvOS)

static char lp_ca_path[1024];

void lp_set_ca_bundle(const char *path)
{
	snprintf(lp_ca_path, sizeof(lp_ca_path), "%s", path ? path : "");
}

#ifdef LP_CURL_CA
// libchiaki's PSN code calls this instead of curl_easy_init (see apple/core/curl_ca_shim.h).
CURL *lp_curl_easy_init(void)
{
	CURL *c = curl_easy_init();
	if(c && lp_ca_path[0])
		curl_easy_setopt(c, CURLOPT_CAINFO, lp_ca_path);
	return c;
}
#endif

// MARK: - Helpers

int lp_wakeup(const char *host, const char regist_key[16], bool ps5)
{
	lp_init();
	char key[17];
	memcpy(key, regist_key, 16);
	key[16] = '\0';
	uint64_t credential = strtoull(key, NULL, 16);
	ChiakiLog log;
	chiaki_log_init(&log, CHIAKI_LOG_ERROR, chiaki_log_cb_print, NULL);
	return chiaki_discovery_wakeup(&log, NULL, host, credential, ps5) == CHIAKI_ERR_SUCCESS ? 0 : 1;
}

uint64_t lp_udp_fullsock_drops(void)
{
#ifdef LP_NO_UDPSTAT
	return 0;
#else
	struct udpstat st;
	size_t len = sizeof(st);
	if(sysctlbyname("net.inet.udp.stats", &st, &len, NULL, 0) != 0)
		return 0;
	return st.udps_fullsock;
#endif
}

int lp_upnp_forward(const char *console_ip, bool ps5, char *external_ip, size_t external_ip_size,
                    char *err, size_t err_size)
{
#ifdef LP_NO_REMOTE
	(void)console_ip; (void)ps5;
	if(external_ip && external_ip_size) external_ip[0] = 0;
	snprintf(err, err_size, "UPnP não está disponível nesta versão");
	return 0;
#else
	if(external_ip && external_ip_size) external_ip[0] = 0;
	if(err && err_size) err[0] = 0;
	int error = 0;
	struct UPNPDev *devs = upnpDiscover(2000, NULL, NULL, 0, 0, 2, &error);
	if(!devs)
	{
		snprintf(err, err_size, "nenhum roteador com UPnP respondeu (ligue o UPnP no roteador)");
		return 0;
	}
	struct UPNPUrls urls;
	struct IGDdatas data;
	char lan[64] = {0}, wan[64] = {0};
	int igd = UPNP_GetValidIGD(devs, &urls, &data, lan, sizeof(lan), wan, sizeof(wan));
	freeUPNPDevlist(devs);
	if(igd <= 0)
	{
		snprintf(err, err_size, "o roteador não aceita pedidos UPnP");
		return 0;
	}
	char ext[40] = {0};
	if(UPNP_GetExternalIPAddress(urls.controlURL, data.first.servicetype, ext) == UPNPCOMMAND_SUCCESS && external_ip)
		snprintf(external_ip, external_ip_size, "%s", ext);

	// Remote Play: TCP 9295 (control), UDP 9296-9297 (stream), UDP 9302 / 987 (wake and search).
	struct { const char *port; const char *proto; } ports[] = {
		{ "9295", "TCP" }, { "9296", "UDP" }, { "9297", "UDP" }, { ps5 ? "9302" : "987", "UDP" },
	};
	int opened = 0;
	int last = 0;
	for(size_t i = 0; i < sizeof(ports) / sizeof(ports[0]); i++)
	{
		int r = UPNP_AddPortMapping(urls.controlURL, data.first.servicetype, ports[i].port, ports[i].port,
			console_ip, "LANPlay", ports[i].proto, NULL, "0");
		if(r == UPNPCOMMAND_SUCCESS)
			opened++;
		else
			last = r;
	}
	if(opened < 4)
		snprintf(err, err_size, "o roteador recusou %d de 4 portas (erro %d). Muitos roteadores só aceitam "
			"UPnP para o próprio aparelho que pede: redirecione as portas à mão.", 4 - opened, last);
	FreeUPNPUrls(&urls);
	return opened;
#endif
}

bool lp_awdl_up(void)
{
#ifdef _WIN32
	return false; // AWDL is Apple's
#else
	struct ifaddrs *list = NULL;
	if(getifaddrs(&list) != 0)
		return false;
	bool up = false;
	for(struct ifaddrs *i = list; i; i = i->ifa_next)
	{
		if(i->ifa_name && strcmp(i->ifa_name, "awdl0") == 0 && (i->ifa_flags & IFF_UP))
		{
			up = true;
			break;
		}
	}
	freeifaddrs(list);
	return up;
#endif
}
