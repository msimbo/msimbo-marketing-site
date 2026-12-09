trigger RTS_OnboardingItemTrigger on RTS_Onboarding_Item__c (before insert, before update, after update) {
    if (Trigger.isBefore) {
        RTS_OnboardingService.beforeSave(Trigger.new, Trigger.oldMap);
    } else {
        RTS_OnboardingService.syncCertifications(Trigger.new, Trigger.oldMap);
    }
}
