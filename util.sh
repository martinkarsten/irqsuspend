#!/bin/bash
# set -v # echo command, print variables
# set -x # echo command, print values

SAR="${SAR:-sar}"
PERF="${PERF:-perf}"
SOCAT="${SOCAT:-socat}"
FGDIR="${FGDIR:-FlameGraph}"
BPFTRACE="${BPFTRACE:-bpftrace}"

function ERROR() {
	echo
	echo ERROR: "$*"
	echo
	exit 1
}

function DEBUG() {
#	echo "$*"
	return
}

function show_cases() {
	case_start=$(grep -Fn "$1 case_start" $2|tail -1|cut -f1 -d:)
	case_end=$(grep -Fn "$1 esac_end" $2|tail -1|cut -f1 -d:)
	case_start=$(($case_start+1))
	case_end=$(($case_end-1))
	cases_available=$(sed -n "${case_start},${case_end}p" $0 | sed 's/#.*//' | tr '\n' ' ' | sed 's/;;/\n/g' | sed 's/).*//;s/[[:blank:]]*//' | grep -Fvw \*)
	echo $cases_available
}

function check_port() {
	port=$1
	shift
	timeout 30s pdsh -w $* "while ! $SOCAT /dev/null TCP:localhost:$port 2>/dev/null; do sleep 1; done"
}


# $1: cpu set
# $2: initial sleep
# $3: event profiling
# $4: memory profiling
# $5: full recording
# $6: flamegraph
# Note: perf stat could use --delay and --timeout options, but perf record needs sleep command anyway
function perf_start() {
	ssh -f $SERVER "sleep $2; \
		[ $3 -gt 0 ] && taskset -c $1 $PERF stat       -C $allcpuset -e $opt_events --no-big-num        -- sleep $3 2>&1; \
		[ $4 -gt 0 ] && taskset -c $1 $PERF mem record -C $allcpuset -F max -o perf.mem.data --ldlat 0  -- sleep $4 2>/dev/null; \
		[ $5 -gt 0 ] && taskset -c $1 $PERF record     -C $allcpuset -F max -o perf.profile.data        -- sleep $5 2>/dev/null; \
		[ $6 -gt 0 ] && taskset -c $1 $PERF record -g  -C $allcpuset -F max -o perf.flamegraph.data     -- sleep $6 2>/dev/null" > $opt_odir/perf-$file.out
	[ "$arg_events" = "power" ] && [ ! -z "$WATTSUP" ] && ssh -f $SERVER "sleep $2; \
		[ $3 -gt 0 ] && taskset -c $1 $WATTSUP -c $3" > $opt_odir/watts-$file.out
}

# $1: memory profiling
# $2: full recording
# $3: flamegraph
function perf_stop() {
	[ $1 -gt 0 ] && {
		ssh $SERVER "timeout 15 $PERF mem report --sort=mem -i perf.mem.data" > $opt_odir/perfmem-$file.out
		ssh $SERVER "rm -f perf.mem.data"
	}
	[ $2 -gt 0 ] && {
		ssh $SERVER "timeout 15 $PERF report -i perf.profile.data" > $opt_odir/profile-$file.out
		ssh $SERVER "rm -f perf.profile.data"
	}
	[ $3 -gt 0 ] && {
		# need ssh -t here, otherwise 'perf script' assumes that stdin is a file and won't run
		ssh -t $SERVER "$PERF script -i perf.flamegraph.data >out.perf && $FGDIR/stackcollapse-perf.pl out.perf >out.folded && $FGDIR/flamegraph.pl out.folded >flamegraph.svg"
		scp $SERVER:flamegraph.svg flamegraph-$file.svg
		ssh $SERVER "rm -f perf.flamegraph.data out.perf out.folded flamegraph.svg"
	}
}

function sartrace_run() {
	ssh -f $SERVER "sleep $2; taskset -c $1 $SAR -P $allcpuset -u ALL 1 $3" > $opt_odir/$SAR-$file.out
}

function tcpcount_start() {
	pdsh -w $DRIVER,$CLIENTS ./tcp.sh >/dev/null
}

function tcpcount_stop() {
	pdsh -w $DRIVER,$CLIENTS ./tcp.sh | sort > $opt_odir/tcp-$file.out
}

function bpftrace_start() {
	ssh -f $SERVER "sudo $BPFTRACE -q -e 'tracepoint:napi:napi_poll { @[args->work] = count(); }' | sort -g -k 2 -t[" > $opt_odir/tracepoll-$file.out
	ssh -f $SERVER "sudo $BPFTRACE -q -e 'tracepoint:napi:napi_debug { @[args->op,args->napi_id,args->cpu,args->data] = count(); }' | sort -g -k 2 -t[" > $opt_odir/tracenapi-$file.out
}

function bpftrace_stop() {
	ssh $SERVER sudo killall -q bpftrace
}

function bpftrace_kill() {
	ssh $SERVER sudo killall -q -9 bpftrace 2>/dev/null
}

function polltrace_start() {
	ssh $SERVER sudo sh -c "'echo hist:key=common_pid.execname,ret > /sys/kernel/debug/tracing/events/syscalls/sys_exit_epoll_wait/trigger'"
}

function polltrace_stop() {
  ssh $SERVER cat /sys/kernel/debug/tracing/events/syscalls/sys_exit_epoll_wait/hist|grep -F mc-worker > $opt_odir/epoll-$file.out
  ssh $SERVER sudo sh -c "'echo \!hist:key=common_pid.execname,ret > /sys/kernel/debug/tracing/events/syscalls/sys_exit_epoll_wait/trigger'"
}

function irqcount_start() {
	ssh $SERVER ./irq.sh $IFACE count > /dev/null
}

function irqcount_stop() {
	ssh $SERVER ./irq.sh $IFACE count > $opt_odir/irq-$file.out
}

function memcached_stats() {
	ssh $SERVER "(echo stats;sleep 1)|telnet localhost 11211" > $opt_odir/stats-$file.out
}
