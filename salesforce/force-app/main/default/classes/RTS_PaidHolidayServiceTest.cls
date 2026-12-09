@IsTest
private class RTS_PaidHolidayServiceTest {

    @IsTest
    static void creditsEnrolledLearnersOnceAndScoresDays() {
        Contact c = new Contact(LastName = 'ZZTEST Holiday');
        insert c;
        pmdm__Program__c program = new pmdm__Program__c(Name = 'ZZTEST Program', pmdm__Status__c = 'Active');
        insert program;
        pmdm__Service__c service = new pmdm__Service__c(Name = 'RTS Foundations', pmdm__Program__c = program.Id, pmdm__Status__c = 'Active');
        insert service;
        pmdm__ProgramCohort__c cohort = new pmdm__ProgramCohort__c(
            Name = 'RTS Cohort ZZTEST', pmdm__Program__c = program.Id, pmdm__Status__c = 'Active',
            pmdm__StartDate__c = Date.newInstance(2026, 11, 2), pmdm__EndDate__c = Date.newInstance(2027, 2, 19)
        );
        insert cohort;
        pmdm__ProgramEngagement__c eng = new pmdm__ProgramEngagement__c(
            Name = 'ZZTEST Engagement', pmdm__Program__c = program.Id, pmdm__Contact__c = c.Id,
            pmdm__ProgramCohort__c = cohort.Id, pmdm__Stage__c = 'Enrolled', pmdm__StartDate__c = Date.newInstance(2026, 11, 2)
        );
        insert eng;

        Test.startTest();
        Integer first = RTS_PaidHolidayService.createCredits(Date.newInstance(2026, 11, 20));
        Integer second = RTS_PaidHolidayService.createCredits(Date.newInstance(2026, 11, 20));
        Test.stopTest();

        System.assertEquals(1, first, 'Only Nov 11 has passed');
        System.assertEquals(0, second, 'Re-running must not duplicate');
        pmdm__ServiceDelivery__c d = [SELECT Day_Credit__c FROM pmdm__ServiceDelivery__c WHERE Paid_Holiday__c = true];
        System.assertEquals(1, d.Day_Credit__c);

        // Day credit: out at 2:00pm ET (19:00Z) counts; out at 12:30pm ET (17:30Z) does not.
        pmdm__ServiceDelivery__c full = new pmdm__ServiceDelivery__c(
            Name = 'ZZ full', pmdm__DeliveryDate__c = Date.newInstance(2026, 11, 5), pmdm__Service__c = service.Id, pmdm__ProgramEngagement__c = eng.Id, pmdm__Contact__c = c.Id,
            Time_In__c = Datetime.newInstanceGmt(2026, 11, 5, 15, 0, 0), Time_Out__c = Datetime.newInstanceGmt(2026, 11, 5, 19, 0, 0));
        pmdm__ServiceDelivery__c early = new pmdm__ServiceDelivery__c(
            Name = 'ZZ early', pmdm__DeliveryDate__c = Date.newInstance(2026, 11, 6), pmdm__Service__c = service.Id, pmdm__ProgramEngagement__c = eng.Id, pmdm__Contact__c = c.Id,
            Time_In__c = Datetime.newInstanceGmt(2026, 11, 6, 15, 0, 0), Time_Out__c = Datetime.newInstanceGmt(2026, 11, 6, 17, 30, 0));
        pmdm__ServiceDelivery__c late = new pmdm__ServiceDelivery__c(
            Name = 'ZZ late', pmdm__DeliveryDate__c = Date.newInstance(2026, 11, 9), pmdm__Service__c = service.Id,
            pmdm__ProgramEngagement__c = eng.Id, pmdm__Contact__c = c.Id,
            Time_In__c = Datetime.newInstanceGmt(2026, 11, 9, 15, 0, 0), Time_Out__c = Datetime.newInstanceGmt(2026, 11, 10, 1, 30, 0));
        pmdm__ServiceDelivery__c stale = new pmdm__ServiceDelivery__c(
            Name = 'ZZ stale', pmdm__DeliveryDate__c = Date.newInstance(2026, 11, 12), pmdm__Service__c = service.Id,
            pmdm__ProgramEngagement__c = eng.Id, pmdm__Contact__c = c.Id,
            Time_In__c = Datetime.newInstanceGmt(2026, 11, 12, 15, 0, 0), Time_Out__c = Datetime.newInstanceGmt(2026, 11, 13, 15, 0, 0));
        insert new List<pmdm__ServiceDelivery__c>{ full, early, late, stale };
        System.assertEquals(1, [SELECT Day_Credit__c FROM pmdm__ServiceDelivery__c WHERE Id = :late.Id].Day_Credit__c, 'Evening checkout after midnight UTC');
        System.assertEquals(0, [SELECT Day_Credit__c FROM pmdm__ServiceDelivery__c WHERE Id = :stale.Id].Day_Credit__c, 'Next-day checkout');
        System.assertEquals(1, [SELECT Day_Credit__c FROM pmdm__ServiceDelivery__c WHERE Id = :full.Id].Day_Credit__c);
        System.assertEquals(0, [SELECT Day_Credit__c FROM pmdm__ServiceDelivery__c WHERE Id = :early.Id].Day_Credit__c);

        System.schedule('ZZTEST holiday', '0 0 3 * * ?', new RTS_PaidHolidayService());
    }
}
