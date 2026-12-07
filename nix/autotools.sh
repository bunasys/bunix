# For a system package that is configured, built and installed the usual
# way and needs nothing else.
#
# $configure_arguments is what the package adds to ./configure.  It is
# split at spaces, so it cannot carry an argument that has one in it: a
# package that needs such an argument, or another step, has a script of
# its own with these four lines in it.
unpack $src
./configure $configure_for_usr ${configure_arguments:-}
make
make DESTDIR=$out install
