# xdg-utils: xdg-open, which a program runs to open a file or an address
# in the application the person chose for it (a link from a terminal, a
# document from a file manager), and xdg-mime, which xdg-open asks what
# that application is.  On niri, which xdg-utils knows of no desktop by,
# xdg-open takes its "generic" way: xdg-mime for the type and its
# application's .desktop file, `file` for the type of a local file.
#
# Only these two of its scripts: the others set a desktop's settings,
# its screensaver or its menus and icons, which nothing here asks of them.
#
# The scripts are made by its own generator, without its configure and
# Makefile: an .in file with the code xdg-utils-common.in has in common,
# and the help that --help prints spliced in.  Upstream makes that help
# from its DocBook pages with xmlto, which bunix does not have; a few
# lines of it stand in here, and --manual prints the same.
unpack $src
cd scripts

cat > xdg-open.txt <<'EOF'
Name

   xdg-open - opens a file or URL in the user's preferred application

Synopsis

   xdg-open { file | URL }

   xdg-open { --help | --manual | --version }

Description

   xdg-open opens a file or URL in the user's preferred application.
EOF
cat > xdg-mime.txt <<'EOF'
Name

   xdg-mime - command line tool for querying information about file type
   handling and adding descriptions for new file types

Synopsis

   xdg-mime query { filetype | default } ...

   xdg-mime default application mimetype(s)

   xdg-mime install [--mode mode] [--novendor] mimetypes-file

   xdg-mime uninstall [--mode mode] mimetypes-file

   xdg-mime { --help | --manual | --version }

Description

   xdg-mime queries and sets file type associations.
EOF

for name in xdg-open xdg-mime; do
    awk -f generate-help-script.awk $name.in | sed -e "s/@NAME@/$name/g" > $name
    # a script that does not parse fails the build, not the first link
    # a person clicks
    sh -n $name
    install -D -m 755 $name $out/usr/bin/$name
done
# --version is xdg-utils-common.in's: the build fails here if the
# generator did not splice it in
sh $out/usr/bin/xdg-open --version | grep -q '^xdg-open [0-9]'
