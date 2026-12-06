# IANA's time zones, compiled by glibc's zic into /usr/share/zoneinfo,
# where glibc, systemd (timedatectl, /etc/localtime) and every program
# that names a zone look for them.
#
# The tarball has no top directory, which unpack would strip.
mkdir tzdata
tar -xf $src --no-same-owner -C tzdata
cd tzdata

# tzdata.zi: every zone and link in one file, which zic compiles and
# which timedatectl reads for its list of zones.  The tarball's own
# Makefile makes it, with its awk scripts.  VERSION_DEPS empty: the
# tarball has its version file already, and the code files the Makefile
# would remake it from are tzcode's, not here.
make VERSION_DEPS= tzdata.zi

zoneinfo=$out/usr/share/zoneinfo
mkdir -p $zoneinfo
# zic's default, slim files: smaller than fat ones, which repeat the data
# in 32 bits for old readers; glibc reads the 64-bit data.
zic -d $zoneinfo tzdata.zi
# The tables tzselect and desktop clocks read: the zones by country, with
# their coordinates, and the countries' names.  leap-seconds.list is
# what some NTP and PTP software reads.
install -m 0644 tzdata.zi zone.tab zone1970.tab iso3166.tab leap-seconds.list $zoneinfo/
