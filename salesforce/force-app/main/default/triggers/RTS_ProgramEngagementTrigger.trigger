trigger RTS_ProgramEngagementTrigger on pmdm__ProgramEngagement__c (after insert) {
    RTS_OnboardingService.handleNewEngagements(Trigger.new);
}
