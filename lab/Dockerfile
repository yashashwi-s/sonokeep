FROM swift:6.1
COPY sqlite3.h sqlite3ext.h /usr/include/
COPY libsqlite3.a libsqlite3.so.0 /usr/lib/x86_64-linux-gnu/
RUN ln -sf libsqlite3.so.0 /usr/lib/x86_64-linux-gnu/libsqlite3.so && ldconfig
