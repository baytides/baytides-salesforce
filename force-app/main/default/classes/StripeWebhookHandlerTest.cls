/**
 * Test class for StripeWebhookHandler
 */
@isTest
private class StripeWebhookHandlerTest {

    @TestSetup
    static void setupData() {
        // Create test GAU
        npsp__General_Accounting_Unit__c gau = new npsp__General_Accounting_Unit__c(
            Name = 'General Fund',
            npsp__Active__c = true
        );
        insert gau;

        // Create test Campaign
        Campaign camp = new Campaign(
            Name = 'Annual Appeal',
            IsActive = true
        );
        insert camp;
    }

    @isTest
    static void testCheckoutSessionCompleted() {
        // Build test payload
        String payload = buildCheckoutPayload();

        Test.startTest();

        RestRequest req = new RestRequest();
        req.requestBody = Blob.valueOf(payload);
        req.httpMethod = 'POST';
        req.requestUri = '/services/apexrest/stripe/webhook/';
        req.headers.put('Stripe-Signature', 'test_signature');

        RestResponse res = new RestResponse();
        RestContext.request = req;
        RestContext.response = res;

        StripeWebhookHandler.handleWebhook();

        Test.stopTest();

        // Verify response
        System.assertEquals(200, res.statusCode, 'Should return 200');

        // Verify Contact was created
        List<Contact> contacts = [SELECT Id, Email, FirstName, LastName FROM Contact WHERE Email = 'donor@example.com'];
        System.assertEquals(1, contacts.size(), 'Should create one contact');
        System.assertEquals('Jane', contacts[0].FirstName);
        System.assertEquals('Donor', contacts[0].LastName);

        // Verify Opportunity was created
        List<Opportunity> opps = [SELECT Id, Amount, StageName FROM Opportunity WHERE npsp__Primary_Contact__c = :contacts[0].Id];
        System.assertEquals(1, opps.size(), 'Should create one opportunity');
        System.assertEquals(100.00, opps[0].Amount);
        System.assertEquals('Closed Won', opps[0].StageName);

        // Verify Payment was created
        List<npe01__OppPayment__c> payments = [SELECT Id, npe01__Paid__c FROM npe01__OppPayment__c WHERE npe01__Opportunity__c = :opps[0].Id];
        System.assert(payments.size() > 0, 'Should have payment record');
    }

    @isTest
    static void testPaymentIntentSucceeded() {
        // Create existing contact first
        Contact c = new Contact(FirstName = 'Existing', LastName = 'Donor', Email = 'existing@example.com');
        insert c;

        String payload = buildPaymentIntentPayload('existing@example.com');

        Test.startTest();

        RestRequest req = new RestRequest();
        req.requestBody = Blob.valueOf(payload);
        req.httpMethod = 'POST';
        req.requestUri = '/services/apexrest/stripe/webhook/';

        RestResponse res = new RestResponse();
        RestContext.request = req;
        RestContext.response = res;

        StripeWebhookHandler.handleWebhook();

        Test.stopTest();

        System.assertEquals(200, res.statusCode);

        // Verify donation was created for existing contact
        List<Opportunity> opps = [SELECT Id, Amount FROM Opportunity WHERE npsp__Primary_Contact__c = :c.Id];
        System.assertEquals(1, opps.size(), 'Should create opportunity for existing contact');
        System.assertEquals(50.00, opps[0].Amount);
    }

    @isTest
    static void testUnknownEventType() {
        String payload = '{"type": "unknown.event", "data": {"object": {}}}';

        Test.startTest();

        RestRequest req = new RestRequest();
        req.requestBody = Blob.valueOf(payload);
        req.httpMethod = 'POST';
        req.requestUri = '/services/apexrest/stripe/webhook/';

        RestResponse res = new RestResponse();
        RestContext.request = req;
        RestContext.response = res;

        StripeWebhookHandler.handleWebhook();

        Test.stopTest();

        System.assertEquals(200, res.statusCode, 'Should return 200 even for unknown events');
    }

    @isTest
    static void testMalformedPayload() {
        String payload = 'not valid json';

        Test.startTest();

        RestRequest req = new RestRequest();
        req.requestBody = Blob.valueOf(payload);
        req.httpMethod = 'POST';
        req.requestUri = '/services/apexrest/stripe/webhook/';

        RestResponse res = new RestResponse();
        RestContext.request = req;
        RestContext.response = res;

        StripeWebhookHandler.handleWebhook();

        Test.stopTest();

        System.assertEquals(400, res.statusCode, 'Should return 400 for malformed payload');
    }

    private static String buildCheckoutPayload() {
        return '{' +
            '"type": "checkout.session.completed",' +
            '"data": {' +
                '"object": {' +
                    '"id": "cs_test_123",' +
                    '"payment_intent": "pi_test_123",' +
                    '"amount_total": 10000,' +
                    '"currency": "usd",' +
                    '"customer_details": {' +
                        '"email": "donor@example.com",' +
                        '"name": "Jane Donor",' +
                        '"address": {' +
                            '"line1": "123 Main St",' +
                            '"city": "San Francisco",' +
                            '"state": "CA",' +
                            '"postal_code": "94102",' +
                            '"country": "US"' +
                        '}' +
                    '},' +
                    '"metadata": {' +
                        '"fund": "General Fund",' +
                        '"campaign": "Annual Appeal"' +
                    '}' +
                '}' +
            '}' +
        '}';
    }

    private static String buildPaymentIntentPayload(String email) {
        return '{' +
            '"type": "payment_intent.succeeded",' +
            '"data": {' +
                '"object": {' +
                    '"id": "pi_test_456",' +
                    '"amount": 5000,' +
                    '"currency": "usd",' +
                    '"receipt_email": "' + email + '",' +
                    '"metadata": {' +
                        '"fund": "General Fund"' +
                    '}' +
                '}' +
            '}' +
        '}';
    }
}
