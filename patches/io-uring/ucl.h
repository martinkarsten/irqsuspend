/******************************************************************************
    Copyright (C) Armin Afsharian, Alireza Salamat, Martin Karsten

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <http://www.gnu.org/licenses/>.
******************************************************************************/
#ifndef _ucl_h_
#define _ucl_h_ 1

#include <liburing.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/queue.h>

#define TESTING_ENABLE_ASSERTIONS 1
#include "syscall_macro.h"

// ---- event-loop mode selection (override with -DUCL_MODE=...) ----
#define UCL_MODE_URING          1   // io_uring owns the loop, optionally waiting on an epoll fd
#define UCL_MODE_EPOLL_EVENTFD  3   // external epoll owns the loop, io_uring wakes it via eventfd

#ifndef UCL_MODE
#define UCL_MODE UCL_MODE_URING
#endif

#if UCL_MODE != UCL_MODE_URING && UCL_MODE != UCL_MODE_EPOLL_EVENTFD
#error "UCL_MODE must be UCL_MODE_URING or UCL_MODE_EPOLL_EVENTFD"
#endif

#define URING_MULTISHOT 1
#define URING_BUFREF    1

static const int RecvNoResult = -999999;

#if defined(URING_MULTISHOT)
struct ucl_buffer {
  char* buffer;
  ssize_t length;
	STAILQ_ENTRY(ucl_buffer) next;
};
STAILQ_HEAD(ucl_bufhead, ucl_buffer);
extern size_t ucl_bgidx;
#endif

#if UCL_MODE == UCL_MODE_URING
struct ucl_epoll_request {
	void (*handler)(void* data, int result);
	void* data;
};
_Static_assert(_Alignof(struct ucl_epoll_request) >= 2, "epoll request tagging needs bit 0 free");
#endif

struct ucl_context {
	struct io_uring ring;
#if UCL_MODE == UCL_MODE_EPOLL_EVENTFD
	int efd;
#endif
#if defined(URING_MULTISHOT)
	char* bufmem;
	struct ucl_buffer* buflinks;
	struct io_uring_buf_ring* bufring;
	size_t bufgroup;
	size_t bufcount;
	size_t bufsize;
	size_t bufmask;
#endif
};

struct ucl_socket;
typedef void (*ucl_handler_t)(struct ucl_socket* usk, unsigned op, int result);

struct ucl_socket {
	void *flow;                // opaque client data, typically some kind of flow used during callback
	struct ucl_context* ctx;
	ucl_handler_t handler;
#if defined(URING_MULTISHOT)
	int fd;                    // fd needed for resubmission of SQE when necessary
	struct ucl_bufhead bufQ;
#endif
	ssize_t status;
};

#define UCL_OP_RECV   (0u << 1)
#define UCL_OP_NOP    (1u << 1)
#define UCL_OP_POLL   (3u << 1)
#define UCL_OP_MASK   7u
_Static_assert(_Alignof(struct ucl_socket) >= 8, "op tagging needs the low 3 bits of ucl_socket* free");

static inline int ucl_register_napi(struct ucl_context* ctx, const struct io_uring_napi* settings) {
	if (!settings) return 0;
	struct io_uring_napi napi = *settings;
	int ret = io_uring_register_napi(&ctx->ring, &napi);
	if (ret < 0) {
		fprintf(stderr, "io_uring_register_napi: %s\n", strerror(-ret));
		return ret;
	}
//	fprintf(stderr, "io_uring NAPI registered: busy_poll_us=%u prefer_busy_poll=%d busy_poll_budget=%u (0=kernel default)\n", settings->busy_poll_to, settings->prefer_busy_poll, settings->busy_poll_budget);
	return 0;
}

static inline void ucl_init_context(struct ucl_context* ctx, size_t entries,
				    size_t bufcount, size_t bufsize) {
	struct io_uring_params params;
	memset(&params, 0, sizeof(struct io_uring_params));
#if UCL_MODE == UCL_MODE_EPOLL_EVENTFD
	params.flags    = IORING_SETUP_SINGLE_ISSUER | IORING_SETUP_COOP_TASKRUN;  // external epoll drains via for_each_cqe with no wait: COOP runs task work on any syscall
#else
	params.flags    = IORING_SETUP_SINGLE_ISSUER | IORING_SETUP_DEFER_TASKRUN; // ring owns the wait (submit_and_wait): DEFER batches completion task work at wait time
#endif
  params.features = IORING_FEAT_NODROP;
	SYSCALL(io_uring_queue_init_params(entries, &ctx->ring, &params));
#if UCL_MODE == UCL_MODE_EPOLL_EVENTFD
	ctx->efd = SYSCALLIO(eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK));
	SYSCALL(io_uring_register_eventfd(&ctx->ring, ctx->efd));
#endif
#if defined(URING_MULTISHOT)
	// set up shared buffer ring with unique buffer group id
	ctx->bufgroup = __atomic_fetch_add(&ucl_bgidx, 1, __ATOMIC_RELAXED);
	ctx->bufcount = bufcount;
	ctx->bufsize = bufsize;
	ctx->bufmask = io_uring_buf_ring_mask(ctx->bufcount);
	ctx->bufring = io_uring_setup_buf_ring(&ctx->ring, ctx->bufcount, ctx->bufgroup, 0, _SysErrnoSet());
	assert(ctx->bufring);
	// allocate memory for buffers and linkage for buffer queues
	SYSCALL(posix_memalign((void**)&ctx->bufmem, ctx->bufsize, ctx->bufcount * ctx->bufsize));
	ctx->buflinks = calloc(ctx->bufcount, sizeof(struct ucl_buffer));
	for (int i = 0; i < ctx->bufcount; i += 1) {
		char* buf = ctx->bufmem + i * ctx->bufsize;
		// set up linkage element
		ctx->buflinks[i].buffer = buf;
		ctx->buflinks[i].length = 0;
		// register buffer with buffer ring
		io_uring_buf_ring_add(ctx->bufring, buf, ctx->bufsize, i, ctx->bufmask, i);
	}
	// commit buffers to buffer ring
	io_uring_buf_ring_advance(ctx->bufring, ctx->bufcount);
#else
	(void)bufcount;
	(void)bufsize;
#endif
}

static inline void ucl_cleanup_context(struct ucl_context* ctx) {
#if UCL_MODE == UCL_MODE_EPOLL_EVENTFD
	io_uring_unregister_eventfd(&ctx->ring);
	close(ctx->efd);
#endif
#if defined(URING_MULTISHOT)
	SYSCALL(io_uring_free_buf_ring(&ctx->ring, ctx->bufring, ctx->bufcount, ctx->bufgroup));
	free(ctx->bufmem);
	free(ctx->buflinks);
#endif
	io_uring_queue_exit(&ctx->ring);
}

static inline void ucl_init_socket(struct ucl_socket* usk, void* flow, struct ucl_context* ctx, ucl_handler_t handler) {
	usk->flow = flow;
	usk->ctx = ctx;
	usk->handler = handler;
	usk->status = RecvNoResult;
#if defined(URING_MULTISHOT)
	usk->fd = -1;
	STAILQ_INIT(&usk->bufQ);
#endif
}

static inline void ucl_submit(struct ucl_context* ctx) {
	SYSCALLIO(io_uring_submit(&ctx->ring));
}

static inline struct io_uring_sqe* ucl_get_sqe(struct ucl_context* ctx) {
	for (;;) {                                               // find sqe, submit if none available
		struct io_uring_sqe* sqe = io_uring_get_sqe(&ctx->ring);
		if (sqe) return sqe;
		ucl_submit(ctx);
	}
}

#if defined(URING_MULTISHOT)
static inline void ucl_prep_recv_multishot(struct ucl_socket* usk) {
	struct ucl_context* ctx = usk->ctx;
	struct io_uring_sqe* sqe = ucl_get_sqe(ctx);
	io_uring_prep_recv_multishot(sqe, usk->fd, NULL, 0, 0);
	io_uring_sqe_set_data(sqe, usk);
	sqe->flags |= IOSQE_BUFFER_SELECT;                       // flag needed for multishot
	sqe->buf_group = ctx->bufgroup;
}
#endif

static inline void ucl_init_recv(struct ucl_socket* usk, int fd) {
#if defined(URING_MULTISHOT)
	usk->fd = fd;
	ucl_prep_recv_multishot(usk);
#else
	(void)usk;
	(void)fd;
#endif
}

static inline void ucl_poll_add(struct ucl_socket* usk, int fd, unsigned mask) {
	struct io_uring_sqe* sqe = ucl_get_sqe(usk->ctx);
	io_uring_prep_poll_add(sqe, fd, mask);
	io_uring_sqe_set_data64(sqe, (uintptr_t)usk | UCL_OP_POLL);
}

static inline void ucl_nop(struct ucl_socket* usk) {
	struct io_uring_sqe* sqe = ucl_get_sqe(usk->ctx);
	io_uring_prep_nop(sqe);
	io_uring_sqe_set_data64(sqe, (uintptr_t)usk | UCL_OP_NOP);
}

#if defined(URING_MULTISHOT)
static inline void ucl_recycle_buffer(struct ucl_context* ctx, size_t idx) {
	io_uring_buf_ring_add(ctx->bufring, ctx->bufmem + idx * ctx->bufsize,
			      ctx->bufsize, idx, ctx->bufmask, 0);
	io_uring_buf_ring_advance(ctx->bufring, 1);
}
#endif

static inline void ucl_detach_socket(struct ucl_socket* usk) {
#if defined(URING_MULTISHOT)
	while (!STAILQ_EMPTY(&usk->bufQ)) {
		struct ucl_buffer* buf = STAILQ_FIRST(&usk->bufQ);
		STAILQ_REMOVE_HEAD(&usk->bufQ, next);
		ucl_recycle_buffer(usk->ctx, buf - usk->ctx->buflinks);
	}
#endif
	usk->ctx = NULL;
}

static inline ssize_t ucl_recv(struct ucl_socket* usk, int fd, void* buffer, size_t length, int flags) {
#if defined(URING_MULTISHOT)
	if (STAILQ_EMPTY(&usk->bufQ)) {
		if (usk->status == 0) return 0;
		*_SysErrnoSet() = usk->status == RecvNoResult ? EAGAIN : -usk->status;
		return -1;
	}
	struct ucl_buffer* nextbuf = STAILQ_FIRST(&usk->bufQ);
	if (length < nextbuf->length) {                        // copy portion of buffer, leave rest in place
		memcpy(buffer, nextbuf->buffer, length);
		nextbuf->buffer += length;
		nextbuf->length -= length;
	} else {                                               // copy remainder of buffer, remove and recycle
		struct ucl_context* ctx = usk->ctx;
		size_t idx = nextbuf - ctx->buflinks;
		length = nextbuf->length;
		memcpy(buffer, nextbuf->buffer, length);
		STAILQ_REMOVE_HEAD(&usk->bufQ, next);
		ucl_recycle_buffer(ctx, idx);
	}
	return length;
#else
	if (usk->status == RecvNoResult) {                     // submit buffer
		struct io_uring_sqe* sqe = ucl_get_sqe(usk->ctx);
		io_uring_prep_recv(sqe, fd, buffer, length, flags);
		io_uring_sqe_set_data(sqe, usk);
		usk->status = -EAGAIN;
	} else if (usk->status >= 0) {                         // operation completed, buffer filled
		ssize_t ret = usk->status;
		usk->status = RecvNoResult;                          // reset status
		return ret;
	}
	*_SysErrnoSet() = -usk->status;
	return -1;
#endif
}

#if defined(URING_MULTISHOT) && defined(URING_BUFREF)
static inline void ucl_recycle_bufref(struct ucl_context* ctx, struct ucl_buffer* buf) {
	ucl_recycle_buffer(ctx, buf - ctx->buflinks);
}

static inline ssize_t ucl_recv_bufref(struct ucl_socket* usk, void** buffer, struct ucl_buffer** ctlbuf) {
	if (STAILQ_EMPTY(&usk->bufQ)) {
		*_SysErrnoSet() = EAGAIN;
		return -1;
	}
	struct ucl_buffer* buf = STAILQ_FIRST(&usk->bufQ);
	STAILQ_REMOVE_HEAD(&usk->bufQ, next);
	if (buf->length > 0) {
		*buffer = buf->buffer;
		*ctlbuf = buf;
	} else {
		ucl_recycle_bufref(usk->ctx, buf);
	}
	return buf->length;
}
#endif

static inline void ucl_poll(struct ucl_context* ctx) {
#if UCL_MODE == UCL_MODE_EPOLL_EVENTFD
	eventfd_t val;
	SYSCALL(eventfd_read(ctx->efd, &val));
#endif
	struct io_uring_cqe* cqe;
	unsigned head;
	size_t cnt = 0;
	io_uring_for_each_cqe(&ctx->ring, head, cqe) {
		uintptr_t data = (uintptr_t)io_uring_cqe_get_data64(cqe);
		cnt += 1;
		if (!data) continue;
#if UCL_MODE == UCL_MODE_URING
		if (data & 1u) {
			struct ucl_epoll_request* req = (struct ucl_epoll_request*)(data & ~(uintptr_t)1u);
			req->handler(req->data, cqe->res);
			continue;
		}
#endif
		struct ucl_socket* usk = (struct ucl_socket*)(data & ~(uintptr_t)UCL_OP_MASK);
		unsigned op = data & UCL_OP_MASK;
		if (usk->ctx != ctx) {
#if defined(URING_MULTISHOT)
			if (op == UCL_OP_RECV && (cqe->flags & IORING_CQE_F_BUFFER))
				ucl_recycle_buffer(ctx, cqe->flags >> IORING_CQE_BUFFER_SHIFT);
#endif
			continue;
		}
		if (op == UCL_OP_RECV) {
#if defined(URING_MULTISHOT)
			if (cqe->flags & IORING_CQE_F_BUFFER) {
				size_t idx = cqe->flags >> IORING_CQE_BUFFER_SHIFT;
				ctx->buflinks[idx].buffer = ctx->bufmem + idx * ctx->bufsize;
				ctx->buflinks[idx].length = cqe->res;
				STAILQ_INSERT_TAIL(&usk->bufQ, &ctx->buflinks[idx], next);
			}
			if (!(cqe->flags & IORING_CQE_F_MORE)) {
				if (cqe->res == -ENOBUFS) ucl_prep_recv_multishot(usk);
				else if (cqe->res <= 0) usk->status = cqe->res;
			}
#else
			usk->status = cqe->res;
#endif
		}
		usk->handler(usk, op, cqe->res);
	}
	io_uring_cq_advance(&ctx->ring, cnt);
}

#if UCL_MODE == UCL_MODE_URING
static inline void ucl_arm_epoll_wait(struct ucl_context* ctx, struct ucl_epoll_request* req,
				      int fd, struct epoll_event* events, int maxevents) {
	struct io_uring_sqe* sqe = ucl_get_sqe(ctx);
	io_uring_prep_epoll_wait(sqe, fd, events, maxevents, 0);
	io_uring_sqe_set_data64(sqe, (uintptr_t)req | 1u);
}

// Wait for at least one completion (or timeout), then drain.
static inline int ucl_wait(struct ucl_context* ctx, struct timespec* timeout) {
	struct io_uring_cqe* cqe;
	int ret;
	if (timeout && !timeout->tv_sec && !timeout->tv_nsec)
		ret = io_uring_submit_and_get_events(&ctx->ring);
	else
		ret = io_uring_submit_and_wait_timeout(&ctx->ring, &cqe, 1,
						       (struct __kernel_timespec*)timeout, NULL);
	if (ret < 0) {
		if (ret == -ETIME) return 0;
		*_SysErrnoSet() = -ret;
		return -1;
	}
	ucl_poll(ctx);
	return 0;
}
#endif

#endif /* _ucl_h_ */
