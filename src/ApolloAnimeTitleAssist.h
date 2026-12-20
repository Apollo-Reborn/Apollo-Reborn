#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

// A second reader for post titles the rules in ApolloAnimeDetection make
// nothing of ("Is Kagurabachi worth watching?"): Apple's on-device model, on
// the iPhones that have it, is asked which series the title names. It runs on
// the device and the title goes nowhere else. Its answer is only ever a name
// to search: one that is not written in the title is thrown away.

// Whether this iPhone has the model to ask at all.
BOOL ApolloAnimeTitleAssistIsAvailable(void);

// Asks the model. `completion` runs once, on the main queue, with the series
// name as the title spells it, or nil (no model, no answer in time, or an
// answer that is not in the title). `requestID` names the request for
// ApolloAnimeTitleAssistCancel.
void ApolloAnimeTitleAssistRead(NSString *postTitle, NSString *requestID,
                                void (^completion)(NSString *_Nullable name));
void ApolloAnimeTitleAssistCancel(NSString *requestID);

__END_DECLS
NS_ASSUME_NONNULL_END
