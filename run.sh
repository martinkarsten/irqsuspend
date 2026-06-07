#!/bin/bash

source $(dirname $0)/util.sh

function usage() {
  echo "$(basename $0) [cp] [options] <server> [<# runs> | clean]"
  echo "Options:"
  echo "-b                 build kernel first"
  echo "-B                 build kernel (with distclean) first"
  echo "-H <host>          build kernel on host <host>"
  echo "-c num             number of server cpus"
  echo "-C num             number of client machines"
  echo "-P                 disable thread pinning"
  echo "-d num             mutilate pipeline depth"
  echo "-F mode            CPU frequency scaling: default/none, scaling, turbo"
  echo "-h                 use hyperthreading mode"
  echo "-m num             number of mutilate threads per client"
  echo "-n num             connections per mutilate thread"
  echo "-p ev1,ev2,...     perf event set"
  echo "-q qps1,qps2,...   offered load rates"
  echo "-s                 set skip flag (-S) in mutilate"
  echo "-t test1,test2,... test cases"
  echo "-D t1,t2,t3,...    gro-timeouts (in usec) for defer experiment"
  echo "-S t1,t2,t3,...    gro-timeouts (in usec) for suspendD experiment"
  echo "-X t1,t2,t3,...    gro-timeouts (in usec) for suspendX experiment"
  echo "-T duration        duration of each in seconds"
  exit 0
}

# copy scripts into local directory
[ "$1" = "cp" ] && {
	[ -f $(basename $0) ] && ERROR scripts already present in this directory
	cp $(dirname $0)/*.sh .
	shift
	echo ./run.sh $* > exp.txt
	exec ./run.sh $*
}

# command-line options: runs, qps, test cases
unset opt_build
unset opt_buildhost
unset arg_cores
arg_clients=0
arg_pin="-Q"
arg_scaling="none"
arg_depth=1
opt_ht=false
unset arg_mutcores
arg_conns=24
opt_events="cycles,instructions"
add_events=true
unset add_opt_events
unset arg_qps
unset arg_skip
TESTCASES=$(show_cases testcases $0)
arg_defer=20,200
arg_suspendD=20,200
arg_suspendX=0,10
arg_time=30
while getopts "bBH:c:C:d:F:hm:n:p:Pq:st:D:S:X:T:" option; do
case $option in
	b) opt_build="-bi";;
	B) opt_build="-biD";;
	H) opt_buildhost=${OPTARG};;
	c) arg_cores=${OPTARG};;
	C) arg_clients=${OPTARG};;
	P) unset arg_pin;;
	d) arg_depth=${OPTARG};;
	F) arg_scaling=${OPTARG};;
	h) opt_ht=true;;
	m) arg_mutcores=${OPTARG};;
	n) arg_conns=${OPTARG};;
	p) opt_events=${OPTARG}; add_events=false;;
	q) arg_qps=$(echo ${OPTARG}|tr , ' ');;
	s) arg_skip=" -S";;
	t) TESTCASES=$(echo ${OPTARG}|tr , ' ');;
	D) arg_defer=${OPTARG};;
	S) arg_suspendD=${OPTARG};;
	X) arg_suspendX=${OPTARG};;
	T) arg_time=${OPTARG};;
	*) usage;;
esac; done
shift $(($OPTIND - 1))

# client & server settings based on server name
[ $# -gt 0 ] || usage
case $1 in
atlas109|red01|red01vm|small|tilly01|tilly01vm|tilly02|node10|husky10)
	hostfile=$(dirname $0)/hostspec.martin.sh;;
*)
	hostfile=$(dirname $0)/hostspec.$1.sh;;
esac
[ -f $hostfile ] && source $hostfile || ERROR cannot find $hostfile
shift


$add_events && [ ! -z "$add_opt_events" ] && opt_events+=",$add_opt_events"

# process options and arguments
$opt_ht && [ $HTBASE -eq 0 ] && ERROR no hyperthreading on $SERVER

[[ $arg_qps ]] && QPS=$arg_qps || QPS="0 $QPS"

[[ $arg_cores ]] && [ $arg_cores -le $MAXCORES ] && CORES=$arg_cores || CORES=$MAXCORES

[[ $arg_mutcores ]] && MUTCORES=$arg_mutcores

[ $# -gt 0 ] && { RUNS=$1; shift; } || RUNS=1

[ $# -gt 0 ] && usage

arg_defer="$(echo $arg_defer|tr , ' ')"
arg_suspendD="$(echo $arg_suspendD|tr , ' ')"
arg_suspendX="$(echo $arg_suspendX|tr , ' ')"

case $arg_scaling in
	scaling|turbo) ;;
	default|none)  unset arg_scaling;;
	*)             ERROR: unknown scaling scheme: $arg_scaling;;
esac

[ "$CLIENTS" ] && [ $arg_clients -gt 0 ] && {
	unset TMPCLIENTS
	cnt=1
	for m in $(echo $CLIENTS|tr , ' '); do
		[ $cnt -ge $arg_clients ] && break
		[ $cnt -eq 1 ] && TMPCLIENTS=$m || TMPCLIENTS+=" $m"
		((cnt+=1))
	done
	[ $cnt -lt $arg_clients ] && echo WARNING: Only $cnt clients available.
	CLIENTS="$TMPCLIENTS"
}

# print summary
echo "server: $SERVER; driver: $DRIVER; clients: $CLIENTS"
echo "tests: $TESTCASES; rates: $QPS; runs: $RUNS"
echo "defer/gro: $arg_defer; suspendD/gro: $arg_suspendD; suspendX/gro: $arg_suspendX"
echo "cores: $CORES; ht: $opt_ht; conns: $arg_conns; mutcores: $MUTCORES"

[ -z "$CLIENTS" ] && allclients="$DRIVER" || allclients="$DRIVER,$CLIENTS"

[ "$RUNS" = "show" ] && exit 0

cleanup() {
	pdsh -w $allclients killall -q -9 mutilate 2>/dev/null
	ssh $SERVER killall -q -9 memcached 2>/dev/null
	$TRACING && bpftrace_kill
}

check_last_file() {
	[ $file ] || return
	[ -s mutilate-$file.out ] || rm -f *-$file.out
}

# basic setup
[ "$CLIENTS" ] && AGENTS=$(for m in $(echo $CLIENTS|tr , ' '); do echo -n " -a $m";done)
MUTARGS="-s $SERVER_IP -K fb_key -V fb_value -i fb_ia -r $MEMKEYS"

# build kernel, if requested
$(dirname $0)/build.sh $opt_build -w $SERVER $opt_buildhost || exit 1

# copy script files
echo "copying scripts to server and clients"
dir=$(dirname $0)
files=$(echo $dir/{irq,setup,util}.sh)
[ -f $dir/servercfg/setup_$SERVER.sh ] && files+=" $dir/servercfg/setup_$SERVER.sh"
scp $files $SERVER: >/dev/null 2>&1 &
for h in $(echo $allclients|tr , ' '); do scp $dir/tcp.sh $h: >/dev/null 2>&1 & done
wait

# checking perf
ssh $SERVER $PERF --help >/dev/null 2>&1 || PERF=$PERFALT
echo perf is $PERF

trap "echo cleaning up; cleanup; wait; check_last_file" EXIT
trap "exit 1" SIGHUP SIGINT SIGQUIT SIGTERM

[ "$RUNS" = "clean" ] && exit 0 # exit trap cleans up
echo "cleaning up"; cleanup

ssh $SERVER ./setup.sh $arg_scaling
ssh $SERVER ./setup.sh -c $BASECORE-$(($BASECORE + $MAXCORES - 1))
ssh $SERVER ./irq.sh $IFACE clean

time3=$(expr $arg_time / 3)
time4=$(expr $arg_time / 4)
time5=$(expr $arg_time / 5)
Time2=$(expr $arg_time \* 2)s

# loop over test cases
for ((run=0;run<$RUNS;run++)); do
[ -f runs ] && [ $run -ge $(cat runs) ] && exit 0
for qps in $QPS; do
for tc in $TESTCASES; do
	conns=$arg_conns; cpus=$CORES
	case "$tc" in # testcases case_start
		baseD)    CL=d; HTSPLIT=true;  GROTO=0;               DEFCNT=0;   IRQTO=0;   MEMVAR="";;
		baseX)    CL=x; HTSPLIT=true;  GROTO=0;               DEFCNT=0;   IRQTO=0;   MEMVAR="";;
		defer)    CL=x; HTSPLIT=true;  GROTO="$arg_defer";    DEFCNT=100; IRQTO=0;   MEMVAR="";;
		napibusy) CL=x; HTSPLIT=false; GROTO=200;             DEFCNT=100; IRQTO=0;   MEMVAR="_MP_Usecs=64   _MP_Budget=64 _MP_Prefer=1";;
		fullbusy) CL=x; HTSPLIT=false; GROTO=5000;            DEFCNT=100; IRQTO=0;   MEMVAR="_MP_Usecs=1000 _MP_Budget=64 _MP_Prefer=1"; MEMSPEC+=" -y";;
		suspendD) CL=x; HTSPLIT=false; GROTO="$arg_suspendD"; DEFCNT=100; IRQTO=100; MEMVAR="_MP_Usecs=0    _MP_Budget=64 _MP_Prefer=1";;
		suspendX) CL=x; HTSPLIT=false; GROTO="$arg_suspendX"; DEFCNT=1;   IRQTO=100; MEMVAR="_MP_Usecs=0    _MP_Budget=64 _MP_Prefer=1";;
		*) echo UNKNOWN TEST CASE $tc; continue;;
	esac          # testcases esac_end
	$opt_ht && {
		base1=$BASECORE
		base2=$(($BASECORE + $HTBASE))
		top1=$(($base1 + $cpus / 2 - 1))
		top2=$(($base2 + $cpus / 2 - 1))
		$HTSPLIT && {
			((cpus/=2))
			runcpuset=$base1-$top1
			irqcpuset=$base2-$top2
			allcpuset=$runcpuset,$irqcpuset
			irqs=$cpus
		} || {
			runcpuset=$base1-$top1,$base2-$top2
			irqcpuset=$runcpuset
			allcpuset=$runcpuset
			irqs=$cpus
		}
	} || {
		base=$BASECORE
		top=$(($base + $cpus - 1));
		runcpuset=$base-$top
		irqcpuset=$runcpuset
		allcpuset=$runcpuset
		irqs=$cpus
	}
	MEMSPEC="-t $cpus -N $cpus $arg_pin -b 32768 -c 32768 -m 10240 -o hashpower=24,no_lru_maintainer,no_lru_crawler"
	MUTSPEC="-c $conns -q $qps -d $arg_depth -u 0.03 $arg_skip"
	eval COALESCING=\$COALESCE$CL
	irqval=$(($IRQTO*1000000))
	for gro in $GROTO; do
		case $tc in
			defer)    tcname=defer$gro;;
			suspendD) tcname=suspendD$gro;;
			suspendX) tcname=suspendX$gro;;
			*)        tcname=$tc;;
		esac
		file=$qps-$tcname-$run; echo && echo -n "***** PREPARING $file "
		[ -f mutilate-$file.out ] && { echo "already done"; continue; }
		groval=$(($gro*1000))
		ssh $SERVER NDCLI=\"$NDCLI\" ./irq.sh -p $IFACE setq $irqs setirqN $OTHER 0 0 setirq1 $irqcpuset 0 $irqs setcoalesce $COALESCING setpoll $groval $DEFCNT $irqval show > setup-$file.out
		printf "$MEMVAR taskset -c $runcpuset $MEMCACHED $MEMSPEC\n\n" > memcached-$file.out
		printf "$MUTILATE -T $MUTCORES $AGENTS $MUTARGS $MUTSPEC --noload -t $arg_time\n\n" >> memcached-$file.out
		printf "SERVER "; ssh -f $SERVER "$MEMVAR taskset -c $runcpuset $MEMCACHED $MEMSPEC" >> memcached-$file.out
		sleep 1
		check_port 11211 $SERVER || echo "SERVER FAILED" | tee -a memcached-$file.out
		[ "$CLIENTS" ] && {
			printf "AGENTS "
			pdsh -w $CLIENTS "ulimit -n 32768 && $MUTILATE -A -T $MUTCORES" 2>/dev/null &
			sleep 1
			check_port 5556 $CLIENTS || echo "AGENTS FAILED" | tee -a memcached-$file.out
		}
		printf "LOAD "; timeout 10s ssh $DRIVER "ulimit -n 32768 && $MUTILATE $MUTARGS --loadonly" || echo "LOAD FAILED" >> memcached-$file.out
		printf "WARM "; timeout 10s ssh $DRIVER "ulimit -n 32768 && $MUTILATE -T $MUTCORES $AGENTS $MUTARGS $MUTSPEC --noload -t 5" >/dev/null 2>&1 || echo "WARMUP FAILED" >> memcached-$file.out
		# ssh $SERVER "sudo sh -c \"echo $file > /dev/kmsg\""
		$TRACING && perf_start $OTHER $opt_events $time3 $time3 0 0
		$TRACING && sartrace_run $OTHER $time3 $time3
		tcpcount_start
		$TRACING && bpftrace_start
		$TRACING && polltrace_start
		irqcount_start
		printf "RUN\n"; timeout $Time2 ssh $DRIVER "ulimit -n 32768 && $MUTILATE -T $MUTCORES $AGENTS $MUTARGS $MUTSPEC --noload -t $arg_time" | tee mutilate-$file.out # experiment
		irqcount_stop
		$TRACING && polltrace_stop
		$TRACING && bpftrace_stop
		tcpcount_stop
		$TRACING && memcached_stats
		pdsh -w $allclients killall -q mutilate
		ssh $SERVER killall -q memcached
		sleep 1
		kill -9 $(jobs -p) 2>/dev/null
		ssh $SERVER killall -q -9 memcached 2>/dev/null
		$TRACING && perf_stop 0 0
		# ssh $SERVER "sudo dmesg -T|tail -5" > dmesg-$file.out
	done
done; done; done

exit 0
