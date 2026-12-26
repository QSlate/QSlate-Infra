# INSTALLED on the Epitech VM since 2026-12-27 (docs/server.md, setup step 3). The bug below
# did not show on kernel 7.0.0-28 but did on 7.0.0-44: Postgres crashed in a loop after an
# unclean stop. Check: `sudo journalctl -k | grep 'DENIED.*signal'` prints nothing new.
#
# containerd's default container profile (contrib/apparmor/template.go, v2.3.4,
# Apache-2.0), rendered for the former Oracle VM, plus the two "//&*" rules below.
#
# Why: on Ubuntu 26.04 (kernel 7.0, kernel.apparmor_restrict_unprivileged_unconfined=1)
# container processes carry the stacked label "cri-containerd.apparmor.d//&unconfined".
# The upstream rules only match the plain name, so processes of one container cannot
# signal each other: PostgreSQL fails with "could not signal for checkpoint:
# Permission denied" and Go's SIGURG preemption is denied.
# Upstream: containerd/containerd#14485, #12886 (fix not released yet).
#
# How: installed as /etc/apparmor.d/cri-containerd.apparmor.d, so apparmor.service
# loads it at boot, before k3s. containerd only generates its own profile when no
# profile with this name is loaded, so this copy wins.
# Remove this file once k3s ships a containerd with the fix.

abi <abi/3.0>,

#include <tunables/global>

profile cri-containerd.apparmor.d flags=(attach_disconnected,mediate_deleted) {
  #include <abstractions/base>

  network,
  capability,
  file,
  umount,
  # Host (privileged) processes may send signals to container processes.
  signal (receive) peer=unconfined,
  # runc may send signals to container processes.
  signal (receive) peer=runc,
  # crun may send signals to container processes.
  signal (receive) peer=crun,
  # Manager may send signals to container processes.
  signal (receive) peer=unconfined,
  # Container processes may send signals amongst themselves.
  signal (send,receive) peer=cri-containerd.apparmor.d,
  # QSlate addition: same, when the label is stacked (see header).
  signal (send,receive) peer=cri-containerd.apparmor.d//&*,

  deny @{PROC}/* w,   # deny write for all files directly in /proc (not in a subdir)
  # deny write to files not in /proc/<number>/** or /proc/sys/**
  deny @{PROC}/{[^1-9/],[^1-9/][^0-9/],[^1-9s/][^0-9y/][^0-9s/],[^1-9/][^0-9/][^0-9/][^0-9/]*}/** w,
  deny @{PROC}/sys/[^k]** w,  # deny /proc/sys except /proc/sys/k* (effectively /proc/sys/kernel)
  deny @{PROC}/sys/kernel/{?,??,[^s][^h][^m]**} w,  # deny everything except shm* in /proc/sys/kernel/
  deny @{PROC}/sysrq-trigger rwklx,
  deny @{PROC}/kcore rwklx,

  deny mount,

  deny /sys/[^f]*/** wklx,
  deny /sys/f[^s]*/** wklx,
  deny /sys/fs/[^c]*/** wklx,
  deny /sys/fs/c[^g]*/** wklx,
  deny /sys/fs/cg[^r]*/** wklx,
  deny /sys/firmware/** rwklx,
  deny /sys/devices/virtual/powercap/** rwklx,
  deny /sys/kernel/security/** rwklx,

  # allow processes within the container to trace each other,
  # provided all other LSM and yama setting allow it.
  ptrace (trace,tracedby,read,readby) peer=cri-containerd.apparmor.d,
  # QSlate addition: same, when the label is stacked (see header).
  ptrace (trace,tracedby,read,readby) peer=cri-containerd.apparmor.d//&*,
}
