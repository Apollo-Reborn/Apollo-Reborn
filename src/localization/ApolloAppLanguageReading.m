// Last in the Makefile's list, so these hooks are outermost: each one answers by
// who called it, and has to be the first to know.
#import "localization/ApolloAppLanguage.h"

__attribute__((constructor)) static void ApolloAppLanguageReadingInit(void) {
    ApolloInstallAppLanguageReadingHooks();
}
