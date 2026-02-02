/**
 * REST endpoint to receive Stripe webhook events
 * Handles checkout.session.completed events to create donations in NPSP
 */
@RestResource(urlMapping='/stripe/webhook/*')
global without sharing class StripeWebhookHandler {

    @HttpPost
    global static void handleWebhook() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;

        try {
            String payload = req.requestBody.toString();
            String stripeSignature = req.headers.get('Stripe-Signature');

            // Parse the event
            Map<String, Object> event = (Map<String, Object>) JSON.deserializeUntyped(payload);
            String eventType = (String) event.get('type');

            // Log the event
            System.debug('Stripe Event Type: ' + eventType);

            if (eventType == 'checkout.session.completed') {
                handleCheckoutCompleted(event);
            } else if (eventType == 'payment_intent.succeeded') {
                handlePaymentSucceeded(event);
            } else if (eventType == 'customer.subscription.created') {
                handleSubscriptionCreated(event);
            }

            res.statusCode = 200;
            res.responseBody = Blob.valueOf('{"received": true}');

        } catch (Exception e) {
            System.debug('Stripe Webhook Error: ' + e.getMessage());
            System.debug('Stack: ' + e.getStackTraceString());
            res.statusCode = 400;
            res.responseBody = Blob.valueOf('{"error": "' + e.getMessage() + '"}');
        }
    }

    /**
     * Handle checkout.session.completed - creates Contact + Opportunity + Payment
     */
    private static void handleCheckoutCompleted(Map<String, Object> event) {
        Map<String, Object> data = (Map<String, Object>) event.get('data');
        Map<String, Object> session = (Map<String, Object>) data.get('object');

        // Extract customer details
        Map<String, Object> customerDetails = (Map<String, Object>) session.get('customer_details');
        String email = (String) customerDetails.get('email');
        String name = (String) customerDetails.get('name');

        // Extract payment details
        Integer amountTotal = (Integer) session.get('amount_total');
        Decimal amount = Decimal.valueOf(amountTotal) / 100; // Convert from cents
        String currency_x = (String) session.get('currency');
        String paymentIntentId = (String) session.get('payment_intent');
        String sessionId = (String) session.get('id');

        // Extract metadata (GAU designation, campaign, tribute, anonymous)
        Map<String, Object> metadata = (Map<String, Object>) session.get('metadata');
        String gauName = metadata != null ? (String) metadata.get('fund') : 'General Fund';
        String campaignName = metadata != null ? (String) metadata.get('campaign') : null;
        String tributeType = metadata != null ? (String) metadata.get('tribute_type') : null;
        String tributeName = metadata != null ? (String) metadata.get('tribute_name') : null;
        Boolean isAnonymous = metadata != null && 'true'.equals((String) metadata.get('anonymous'));

        // Create or find Contact
        Contact donor = findOrCreateContact(email, name, customerDetails);

        // Find GAU
        Id gauId = findGAU(gauName);

        // Find Campaign if specified
        Id campaignId = campaignName != null ? findCampaign(campaignName) : null;

        // Build description
        String description = 'Online donation via Stripe. Session ID: ' + sessionId;

        // Map tribute type to NPSP picklist values
        String npspTributeType = null;
        if (tributeType == 'in_honor') {
            npspTributeType = 'Honor';
        } else if (tributeType == 'in_memory') {
            npspTributeType = 'Memorial';
        }

        // Create Opportunity (Donation)
        // Anonymous donors still receive receipts, just not listed publicly
        Opportunity donation = new Opportunity(
            Name = donor.FirstName + ' ' + donor.LastName + ' Donation ' + Date.today().format(),
            AccountId = donor.AccountId,
            npsp__Primary_Contact__c = donor.Id,
            Amount = amount,
            StageName = 'Closed Won',
            CloseDate = Date.today(),
            CampaignId = campaignId,
            Description = description,
            npsp__Tribute_Type__c = npspTributeType,
            npsp__Honoree_Name__c = tributeName,
            Anonymous_Donation__c = isAnonymous
        );
        insert donation;

        // Create GAU Allocation if we have a GAU
        if (gauId != null) {
            npsp__Allocation__c allocation = new npsp__Allocation__c(
                npsp__General_Accounting_Unit__c = gauId,
                npsp__Opportunity__c = donation.Id,
                npsp__Amount__c = amount
            );
            insert allocation;
        }

        // Create NPSP Payment record
        npe01__OppPayment__c payment = new npe01__OppPayment__c(
            npe01__Opportunity__c = donation.Id,
            npe01__Payment_Amount__c = amount,
            npe01__Payment_Date__c = Date.today(),
            npe01__Paid__c = true,
            npe01__Payment_Method__c = 'Credit Card',
            npe01__Check_Reference_Number__c = paymentIntentId
        );
        insert payment;

        System.debug('Created donation: ' + donation.Id + ' for ' + amount + ' from ' + email);
    }

    /**
     * Handle payment_intent.succeeded for direct payment intents
     */
    private static void handlePaymentSucceeded(Map<String, Object> event) {
        // Similar logic for payment intents not from checkout sessions
        Map<String, Object> data = (Map<String, Object>) event.get('data');
        Map<String, Object> paymentIntent = (Map<String, Object>) data.get('object');

        String receiptEmail = (String) paymentIntent.get('receipt_email');
        if (receiptEmail == null) {
            System.debug('No receipt email on payment intent, skipping');
            return;
        }

        Integer amount = (Integer) paymentIntent.get('amount');
        Decimal amountDecimal = Decimal.valueOf(amount) / 100;
        String paymentIntentId = (String) paymentIntent.get('id');

        Map<String, Object> metadata = (Map<String, Object>) paymentIntent.get('metadata');
        String gauName = metadata != null ? (String) metadata.get('fund') : 'General Fund';

        // Find existing contact by email
        List<Contact> contacts = [SELECT Id, FirstName, LastName, AccountId FROM Contact WHERE Email = :receiptEmail LIMIT 1];
        if (contacts.isEmpty()) {
            System.debug('No contact found for email: ' + receiptEmail);
            return;
        }

        Contact donor = contacts[0];
        Id gauId = findGAU(gauName);

        // Create donation
        Opportunity donation = new Opportunity(
            Name = donor.FirstName + ' ' + donor.LastName + ' Donation ' + Date.today().format(),
            AccountId = donor.AccountId,
            npsp__Primary_Contact__c = donor.Id,
            Amount = amountDecimal,
            StageName = 'Closed Won',
            CloseDate = Date.today(),
            Description = 'Online donation via Stripe. Payment Intent: ' + paymentIntentId
        );
        insert donation;

        if (gauId != null) {
            npsp__Allocation__c allocation = new npsp__Allocation__c(
                npsp__General_Accounting_Unit__c = gauId,
                npsp__Opportunity__c = donation.Id,
                npsp__Amount__c = amountDecimal
            );
            insert allocation;
        }

        npe01__OppPayment__c payment = new npe01__OppPayment__c(
            npe01__Opportunity__c = donation.Id,
            npe01__Payment_Amount__c = amountDecimal,
            npe01__Payment_Date__c = Date.today(),
            npe01__Paid__c = true,
            npe01__Payment_Method__c = 'Credit Card',
            npe01__Check_Reference_Number__c = paymentIntentId
        );
        insert payment;
    }

    /**
     * Handle subscription created for recurring donations
     */
    private static void handleSubscriptionCreated(Map<String, Object> event) {
        Map<String, Object> data = (Map<String, Object>) event.get('data');
        Map<String, Object> subscription = (Map<String, Object>) data.get('object');

        String customerId = (String) subscription.get('customer');
        String subscriptionId = (String) subscription.get('id');

        // Get subscription items for amount
        List<Object> items = (List<Object>) ((Map<String, Object>) subscription.get('items')).get('data');
        if (items.isEmpty()) return;

        Map<String, Object> item = (Map<String, Object>) items[0];
        Map<String, Object> price = (Map<String, Object>) item.get('price');
        Integer unitAmount = (Integer) price.get('unit_amount');
        Decimal amount = Decimal.valueOf(unitAmount) / 100;
        String interval = (String) ((Map<String, Object>) price.get('recurring')).get('interval');

        Map<String, Object> metadata = (Map<String, Object>) subscription.get('metadata');
        String email = metadata != null ? (String) metadata.get('email') : null;
        String gauName = metadata != null ? (String) metadata.get('fund') : 'General Fund';

        if (email == null) {
            System.debug('No email in subscription metadata');
            return;
        }

        // Find contact
        List<Contact> contacts = [SELECT Id, FirstName, LastName, AccountId FROM Contact WHERE Email = :email LIMIT 1];
        if (contacts.isEmpty()) {
            System.debug('No contact found for email: ' + email);
            return;
        }

        Contact donor = contacts[0];
        Id gauId = findGAU(gauName);

        // Create NPSP Recurring Donation
        npe03__Recurring_Donation__c rd = new npe03__Recurring_Donation__c(
            npe03__Contact__c = donor.Id,
            npe03__Amount__c = amount,
            npsp__RecurringType__c = 'Open',
            npsp__InstallmentFrequency__c = 1,
            npe03__Installment_Period__c = interval == 'month' ? 'Monthly' : 'Yearly',
            npsp__Status__c = 'Active',
            npsp__PaymentMethod__c = 'Credit Card',
            npe03__Open_Ended_Status__c = 'Open',
            npsp__CommitmentId__c = subscriptionId
        );
        insert rd;

        System.debug('Created recurring donation: ' + rd.Id + ' for ' + amount + '/' + interval);
    }

    /**
     * Find or create a Contact based on email
     */
    private static Contact findOrCreateContact(String email, String name, Map<String, Object> customerDetails) {
        // Try to find existing contact
        List<Contact> existing = [SELECT Id, FirstName, LastName, AccountId FROM Contact WHERE Email = :email LIMIT 1];
        if (!existing.isEmpty()) {
            return existing[0];
        }

        // Parse name
        String firstName = 'Unknown';
        String lastName = 'Donor';
        if (name != null && name.contains(' ')) {
            Integer spaceIndex = name.lastIndexOf(' ');
            firstName = name.substring(0, spaceIndex);
            lastName = name.substring(spaceIndex + 1);
        } else if (name != null) {
            lastName = name;
        }

        // Get address if available
        Map<String, Object> address = customerDetails != null ?
            (Map<String, Object>) customerDetails.get('address') : null;

        // Create new contact (NPSP will create household account)
        Contact newContact = new Contact(
            FirstName = firstName,
            LastName = lastName,
            Email = email
        );

        if (address != null) {
            newContact.MailingStreet = (String) address.get('line1');
            newContact.MailingCity = (String) address.get('city');
            newContact.MailingState = (String) address.get('state');
            newContact.MailingPostalCode = (String) address.get('postal_code');
            newContact.MailingCountry = (String) address.get('country');
        }

        insert newContact;

        // Re-query to get the AccountId (created by NPSP trigger)
        return [SELECT Id, FirstName, LastName, AccountId FROM Contact WHERE Id = :newContact.Id];
    }

    /**
     * Find GAU by name
     */
    private static Id findGAU(String gauName) {
        if (gauName == null) return null;

        List<npsp__General_Accounting_Unit__c> gaus = [
            SELECT Id FROM npsp__General_Accounting_Unit__c
            WHERE Name = :gauName AND npsp__Active__c = true
            LIMIT 1
        ];
        return gaus.isEmpty() ? null : gaus[0].Id;
    }

    /**
     * Find Campaign by name
     */
    private static Id findCampaign(String campaignName) {
        if (campaignName == null) return null;

        List<Campaign> campaigns = [
            SELECT Id FROM Campaign
            WHERE Name = :campaignName AND IsActive = true
            LIMIT 1
        ];
        return campaigns.isEmpty() ? null : campaigns[0].Id;
    }
}
