# Argon2d kernel-memory KDF for the sealed data store.  The Nexus 5
# port links this source directly through ports/nexus5/CMakeLists.txt.
idf_component_register(SRCS "argon2d.c"
                       INCLUDE_DIRS "."
                       PRIV_REQUIRES pthread)
