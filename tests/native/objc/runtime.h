#ifndef TEST_OBJC_RUNTIME_H
#define TEST_OBJC_RUNTIME_H
#include <stddef.h>
typedef void *id;
typedef const char *SEL;
typedef void (*IMP)(void);
typedef struct TestClass *Class;
typedef struct TestMethod *Method;
typedef struct TestIvar *Ivar;
Class objc_getClass(const char *name);
Class object_getClass(id object);
SEL sel_registerName(const char *name);
Method class_getInstanceMethod(Class cls, SEL selector);
Ivar class_getInstanceVariable(Class cls, const char *name);
size_t class_getInstanceSize(Class cls);
ptrdiff_t ivar_getOffset(Ivar ivar);
const char *ivar_getTypeEncoding(Ivar ivar);
const char *method_getTypeEncoding(Method method);
IMP method_getImplementation(Method method);
IMP method_setImplementation(Method method, IMP implementation);
#endif
