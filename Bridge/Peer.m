#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/poll.h>
#include <unistd.h>
#include "Peer.h"

static NSString *ownTeam(void) {
    SecCodeRef selfCode=NULL;
    CFDictionaryRef info=NULL;
    if (SecCodeCopySelf(0,&selfCode)) return nil;
    OSStatus rc=SecCodeCopySigningInformation(selfCode,kSecCSSigningInformation,&info);
    CFRelease(selfCode);
    if (rc) return nil;
    NSDictionary *details=CFBridgingRelease(info);
    return details[(__bridge NSString*)kSecCodeInfoTeamIdentifier];
}

int orbit_trusted(int fd, int expectHost) {
    uid_t uid;
    gid_t gid;
    audit_token_t token;
    socklen_t size = sizeof(token);
    if (getpeereid(fd,&uid,&gid) || uid!=geteuid() ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&token,&size) || size!=sizeof(token)) return 0;
    NSString *team=ownTeam();
    if (team.length!=10) return 0;
    NSString *identifier=expectHost ? @"local.orbit.diskprototype.alpha" : @"local.orbit.alpha.bridge";
    NSDictionary *attrs=@{(__bridge NSString*)kSecGuestAttributeAudit:[NSData dataWithBytes:&token length:size]};
    SecCodeRef guest=NULL;
    SecRequirementRef requirement=NULL;
    NSString *rule=[NSString stringWithFormat:@"anchor apple generic and identifier \"%@\" and certificate leaf[subject.OU] = \"%@\"", identifier,team];
    OSStatus rc=SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,0,&guest);
    if (!rc) rc=SecRequirementCreateWithString((__bridge CFStringRef)rule,0,&requirement);
    if (!rc) rc=SecCodeCheckValidity(guest,kSecCSStrictValidate,requirement);
    if (requirement) CFRelease(requirement);
    if (guest) CFRelease(guest);
    return rc==errSecSuccess;
}

// A private per-uid directory. Refuse foreign/symlink directories and live endpoints.
static int endpoint(int host) {
    char folder[80];
    #ifdef ORBIT_TEST
    snprintf(folder,sizeof folder,"/private/tmp/orbit-tests-%u",geteuid());
    #else
    snprintf(folder,sizeof folder,"/private/tmp/orbit-alpha-%u",geteuid());
    #endif
    if (host && mkdir(folder,0700) && errno!=EEXIST) return -1;
    struct stat st;
    if (lstat(folder,&st) || !S_ISDIR(st.st_mode) || st.st_uid!=geteuid() || (st.st_mode&077)) return -1;
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    snprintf(addr.sun_path,sizeof addr.sun_path,"%s/query.sock",folder);
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0) return -1;
    fcntl(fd,F_SETFD,FD_CLOEXEC);
    int one=1;
    setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one);
    if (!host) {
        if (!connect(fd,(struct sockaddr*)&addr,sizeof addr)) return fd;
    } else {
        if (!lstat(addr.sun_path,&st)) {
            if (!S_ISSOCK(st.st_mode) || st.st_uid!=geteuid()) goto fail;
            int test=socket(AF_UNIX,SOCK_STREAM,0);
            if (test<0) goto fail;
            int stale=connect(test,(struct sockaddr*)&addr,sizeof addr)<0 && errno==ECONNREFUSED;
            close(test);
            if (!stale || unlink(addr.sun_path)) goto fail;
        }
        if (!bind(fd,(struct sockaddr*)&addr,sizeof addr) && !listen(fd,8)) return fd;
    }
fail:
    close(fd);
    return -1;
}
int orbit_listen(void) {return endpoint(1);}
int orbit_dial(void) {return endpoint(0);}
int orbit_accept(int socket) {
    int fd=accept(socket,NULL,NULL);
    if (fd>=0) {
        int one=1;
        fcntl(fd,F_SETFD,FD_CLOEXEC);
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one);
    }
    return fd;
}
static int transfer(int fd,void *buf,int len,int sendData) {
    while (len>0) {
        struct pollfd p={fd,sendData ? POLLOUT : POLLIN,0};
        if (poll(&p,1,sendData ? 2000 : 120000)<=0) return 0;
        ssize_t count=sendData ? send(fd,buf,len,MSG_DONTWAIT) : recv(fd,buf,len,MSG_DONTWAIT);
        if (count<=0) return 0;
        len-=count;
        buf=(char *)buf+count;
    }
    return 1;
}
int orbit_send(int fd,const void *data,int size) {
    return size>0 && size<=262144 && transfer(fd,&size,4,1) && transfer(fd,(void*)data,size,1);
}
int orbit_receive(int fd,void *data,int capacity) {
    int size;
    if (!transfer(fd,&size,4,0) || size<=0 || size>capacity || !transfer(fd,data,size,0)) return 0;
    return size;
}
