CC ?= cc
CFLAGS ?= -std=c11 -Wall -Wextra -Werror -O2 -I..

test_argon2d: test_argon2d.c ../argon2d.c ../argon2d.h
	$(CC) $(CFLAGS) -o $@ test_argon2d.c ../argon2d.c -pthread

test: test_argon2d
	./test_argon2d

clean:
	rm -f test_argon2d

.PHONY: test clean
