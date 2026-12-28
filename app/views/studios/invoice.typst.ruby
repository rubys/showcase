typst_bundle 'invoice', { invoices: [invoice_data(@studio, @invoices[@studio])],
  description: @event.student_package_description.presence, payment_due: @event.payment_due.presence }
