//
//  GoalsViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 17/06/2025.
//

import UIKit

//The view controller is used to display the list of user goals and allows adding or deleting them
class GoalsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    @IBOutlet weak var tableView: UITableView!

    override func viewDidLoad() {
        super.viewDidLoad()

        //This sets the table view's delegate and data source to this specific view controller
        tableView.delegate = self
        tableView.dataSource = self

        //Navbar button to add new goals when clicked
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addGoalTapped))
    }

    //Function that is called whenever the plus button is tapped
    @objc func addGoalTapped() {
        //This loads the AddGoalViewController from the storyboard
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        if let addGoalVC = storyboard.instantiateViewController(withIdentifier: "AddGoalViewController") as? AddGoalViewController {
            //The view controller is set as the delegate in order to receive updates when new goals are added
            addGoalVC.delegate = self
            navigationController?.pushViewController(addGoalVC, animated: true)
        }
    }

    //Returns the number of goals to be displayed in the table view
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return GoalDataManager.shared.goals.count
    }

    //Each table view is then configured to display the goal title
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {

        let cell = tableView.dequeueReusableCell(withIdentifier: "GoalCell", for: indexPath)
        let goal = GoalDataManager.shared.goals[indexPath.row]
        cell.textLabel?.text = goal.title
        return cell
    }


    //Swipe to delete functionality for removing a goal
    func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete {
            //The goal has to be removed from the data manager, then from the table view
            GoalDataManager.shared.goals.remove(at: indexPath.row)
            tableView.deleteRows(at: [indexPath], with: .automatic)
        }
    }
}

//An extension that allows the GoalsViewController to receive updates whenever a new goal is added
extension GoalsViewController: AddGoalViewControllerDelegate {
    func didAddGoal() {
        //Reloads table data to update what the user sees
        tableView.reloadData()
    }
}
