#pragma once
#include <stdint.h>
int orbit_listen(void);
int orbit_dial(void);
int orbit_accept(int socket);
int orbit_trusted(int fd, int expectHost);
int orbit_send(int fd,const void *data,int size);
int orbit_receive(int fd,void *data,int capacity);
