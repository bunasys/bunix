# IANA's time zones, compiled by glibc's zic into /usr/share/zoneinfo.
#
# The tarball has no top directory, which unpack would strip.
mkdir tzdata
tar -xf $src --no-same-owner -C tzdata
cd tzdata

# tzdata.zi, every zone and link in one file, which timedatectl lists the
# zones from, is made by the tarball's Makefile.  VERSION_DEPS empty: the
# tarball has its version file already, and the code files the Makefile
# would remake it from are tzcode's, not here.
make VERSION_DEPS= tzdata.zi

zoneinfo=$out/usr/share/zoneinfo
mkdir -p $zoneinfo
# Slim: fat files repeat the data in 32 bits for old readers, and glibc
# reads the 64-bit data.
zic -b slim -d $zoneinfo tzdata.zi
# The zones by country, with the countries' names, for a program that
# lets a person pick one on a map or by country; and the leap seconds
# list, which NTP software reads.
install -m 0644 tzdata.zi zone.tab zone1970.tab iso3166.tab leap-seconds.list $zoneinfo/
